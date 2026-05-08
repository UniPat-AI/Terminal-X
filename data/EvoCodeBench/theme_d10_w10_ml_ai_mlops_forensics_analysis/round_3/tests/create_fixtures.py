#!/usr/bin/env python3
"""Generate test fixtures for mlforge forensics engine."""
import struct, hashlib, json, os, sys, math, random, datetime

def fnv1a_64(data):
    h = 0xcbf29ce484222325
    for b in data:
        h ^= b
        h = (h * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF
    return h

def make_tensor_data(shape, seed=42):
    r = random.Random(seed)
    n = 1
    for s in shape:
        n *= s
    data = bytearray()
    for _ in range(n):
        data += struct.pack('<f', r.gauss(0, 1))
    return bytes(data)

def fmt_ts(unix_ts):
    return datetime.datetime.utcfromtimestamp(unix_ts).strftime('%Y-%m-%dT%H:%M:%SZ')

def write_mlck(path, tensors, metadata, prov, tamper_tensor=None):
    tensor_blob = bytearray()
    for name, dtype, shape, raw_data in tensors:
        nb = name.encode('utf-8')
        tensor_blob += struct.pack('<H', len(nb)) + nb
        tensor_blob += struct.pack('BB', dtype, len(shape))
        for s in shape:
            tensor_blob += struct.pack('<I', s)
        actual = bytearray(raw_data)
        cksum = hashlib.sha256(raw_data).digest()
        if tamper_tensor == name and len(actual) > 0:
            actual[0] = (actual[0] + 1) % 256
        tensor_blob += struct.pack('<Q', len(raw_data))
        tensor_blob += actual
        tensor_blob += cksum

    meta_blob = bytearray()
    for k, v in metadata.items():
        kb, vb = k.encode('utf-8'), v.encode('utf-8')
        meta_blob += struct.pack('<H', len(kb)) + kb
        meta_blob += struct.pack('<I', len(vb)) + vb

    prov_blob = bytearray()
    prov_blob += prov['git_commit'].encode('ascii').ljust(40, b'0')[:40]
    prov_blob += prov.get('dataset_hash', b'\x01' * 32)
    prov_blob += prov.get('config_hash', b'\x02' * 32)
    prov_blob += struct.pack('<q', prov['training_timestamp'])
    prov_blob += struct.pack('<d', prov['training_duration'])
    fw = prov['framework'].encode('utf-8')
    prov_blob += struct.pack('<H', len(fw)) + fw
    fwv = prov['framework_version'].encode('utf-8')
    prov_blob += struct.pack('<H', len(fwv)) + fwv
    prov_blob += struct.pack('<I', prov['epoch'])
    prov_blob += struct.pack('<Q', prov['global_step'])
    prov_blob += struct.pack('<d', prov['learning_rate'])
    ph = prov.get('parent_hash', '').encode('utf-8')
    prov_blob += struct.pack('<H', len(ph))
    if ph:
        prov_blob += ph

    hdr_size = 56
    meta_off = hdr_size + len(tensor_blob)
    prov_off = meta_off + len(meta_blob)

    hdr = bytearray()
    hdr += b'MLCK'
    hdr += struct.pack('<HH', 1, 0)
    hdr += struct.pack('<II', len(tensors), len(metadata))
    hdr += struct.pack('<QQQ', meta_off, prov_off, 0)
    hdr += struct.pack('<q', prov['creation_timestamp'])
    assert len(hdr) == 48
    hdr += struct.pack('<Q', fnv1a_64(hdr))

    file_data = bytes(hdr) + bytes(tensor_blob) + bytes(meta_blob) + bytes(prov_blob)
    with open(path, 'wb') as f:
        f.write(file_data)
    return hashlib.sha256(file_data).hexdigest()

def main():
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)

    w1, b1 = make_tensor_data([4,3], 42), make_tensor_data([4], 43)
    h1 = write_mlck(os.path.join(out, 'model_epoch1.mlck'),
        [('layer1.weight', 0, [4,3], w1), ('layer1.bias', 0, [4], b1)],
        {'model_name': '"test_model"'},
        {'git_commit': 'a'*40, 'dataset_hash': b'\x01'*32, 'config_hash': b'\x02'*32,
         'training_timestamp': 1705305600, 'training_duration': 7200.0,
         'framework': 'PyTorch', 'framework_version': '2.1.0',
         'epoch': 1, 'global_step': 5000, 'learning_rate': 0.001,
         'parent_hash': '', 'creation_timestamp': 1705312800})

    w2, b2 = make_tensor_data([4,3], 44), make_tensor_data([4], 45)
    h2 = write_mlck(os.path.join(out, 'model_epoch2.mlck'),
        [('layer1.weight', 0, [4,3], w2), ('layer1.bias', 0, [4], b2)],
        {'model_name': '"test_model"'},
        {'git_commit': 'b'*40, 'dataset_hash': b'\x01'*32, 'config_hash': b'\x02'*32,
         'training_timestamp': 1705312800, 'training_duration': 14400.0,
         'framework': 'PyTorch', 'framework_version': '2.1.0',
         'epoch': 2, 'global_step': 10000, 'learning_rate': 0.0005,
         'parent_hash': h1, 'creation_timestamp': 1705320000})

    w3, b3 = make_tensor_data([4,3], 46), make_tensor_data([4], 47)
    write_mlck(os.path.join(out, 'model_epoch3.mlck'),
        [('layer1.weight', 0, [4,3], w3), ('layer1.bias', 0, [4], b3)],
        {'model_name': '"test_model"'},
        {'git_commit': 'c'*40, 'dataset_hash': b'\x01'*32, 'config_hash': b'\x02'*32,
         'training_timestamp': 1705320000, 'training_duration': 21600.0,
         'framework': 'PyTorch', 'framework_version': '2.1.0',
         'epoch': 3, 'global_step': 15000, 'learning_rate': 0.00025,
         'parent_hash': h2, 'creation_timestamp': 1705327200},
        tamper_tensor='layer1.weight')

    # Shard 1: epoch 0, steps 0-99
    base = 1705305600
    lines = []
    for s in range(100):
        lines.append(json.dumps({'ts': fmt_ts(base+s*60), 'epoch':0, 'step':s,
            'loss': round(5.0*math.exp(-s/50.0), 4), 'lr': 0.001,
            'grad_norm': round(1.5+0.1*math.sin(s*0.3), 4),
            'acc': round(min(0.1+0.005*s, 0.6), 4), 'event':'step'}))
    with open(os.path.join(out, 'shard_001.jsonl'), 'w') as f:
        f.write('\n'.join(lines)+'\n')

    # Shard 2: epoch 0 steps 80-120 (conflict overlap), epoch 1 steps 0-80 (spike at 75)
    lines = []
    base_e0_s2 = base + 80*60 + 120  # later ts for overlap
    for s in range(80, 121):
        lines.append(json.dumps({'ts': fmt_ts(base_e0_s2+(s-80)*60), 'epoch':0, 'step':s,
            'loss': round(4.8*math.exp(-s/50.0), 4), 'lr': 0.001,
            'grad_norm': round(1.5+0.1*math.sin(s*0.3), 4),
            'acc': round(min(0.12+0.005*s, 0.62), 4), 'event':'step'}))
    base_e1 = base + 7200
    for s in range(81):
        gn = round(1.5+0.1*math.sin(s*0.3), 4)
        if s == 75:
            gn = 50.0
        lines.append(json.dumps({'ts': fmt_ts(base_e1+s*60), 'epoch':1, 'step':s,
            'loss': round(3.0*math.exp(-s/60.0), 4), 'lr': 0.001,
            'grad_norm': gn, 'acc': round(min(0.4+0.003*s, 0.7), 4), 'event':'step'}))
    with open(os.path.join(out, 'shard_002.jsonl'), 'w') as f:
        f.write('\n'.join(lines)+'\n')

    # Shard 3: epoch 1 steps 70-80 (identical overlap), gap, then 200-250
    lines = []
    for s in range(70, 81):
        gn = round(1.5+0.1*math.sin(s*0.3), 4)
        if s == 75:
            gn = 50.0
        lines.append(json.dumps({'ts': fmt_ts(base_e1+s*60), 'epoch':1, 'step':s,
            'loss': round(3.0*math.exp(-s/60.0), 4), 'lr': 0.001,
            'grad_norm': gn, 'acc': round(min(0.4+0.003*s, 0.7), 4), 'event':'step'}))
    base_late = base_e1 + 4*3600 + 200*60
    for s in range(200, 251):
        lines.append(json.dumps({'ts': fmt_ts(base_late+(s-200)*60), 'epoch':1, 'step':s,
            'loss': round(2.5*math.exp(-(s-200)/60.0), 4), 'lr': 0.001,
            'grad_norm': round(1.5+0.1*math.sin(s*0.3), 4),
            'acc': round(min(0.5+0.002*(s-200), 0.65), 4), 'event':'step'}))
    with open(os.path.join(out, 'shard_003.jsonl'), 'w') as f:
        f.write('\n'.join(lines)+'\n')

    with open(os.path.join(out, 'config_train.json'), 'w') as f:
        json.dump({'model_name':'test_model','dataset':'test-dataset',
            'batch_size':32,'learning_rate':0.001,'lr_schedule':'constant',
            'weight_decay':0.0001,'epochs':5,'optimizer':'adam','seed':42}, f)

if __name__ == '__main__':
    main()
