#!/bin/bash
# This script sets up the initial environment state with dangling symlinks
# It runs during Docker build to simulate the crash state

cd /app/project

# Create placeholder object files in module obj dirs
for mod in core network utils auth crypto storage api logging_mod config scheduler legacy_compat plugins; do
    mkdir -p "$mod/obj" "$mod/include" "$mod/src"
    touch "$mod/obj/placeholder.o"
done

# Create specific object files matching build logs
touch core/obj/init.o core/obj/memory.o core/obj/errors.o
touch network/obj/socket.o network/obj/protocol.o network/obj/dns.o
touch utils/obj/strings.o utils/obj/collections.o utils/obj/hash.o
touch auth/obj/tokens.o auth/obj/session.o
touch crypto/obj/cipher.o crypto/obj/hash_algo.o crypto/obj/random.o
touch storage/obj/backend.o storage/obj/cache.o
touch api/obj/routes.o api/obj/middleware.o
touch logging_mod/obj/logger.o logging_mod/obj/formatter.o
touch config/obj/parser.o config/obj/loader.o
touch scheduler/obj/worker.o scheduler/obj/queue.o
touch plugins/obj/loader.o plugins/obj/registry.o
touch legacy_compat/obj/wrapper.o legacy_compat/obj/adapter.o

# Create actual library files in shared location (reorganization completed)
mkdir -p lib/shared
for lib in libcore libconfig libutils libcrypto libauth libnetwork libstorage liblogging libapi libplugins liblegacy_compat libscheduler; do
    echo "ARCHIVE" > "lib/shared/${lib}.a"
done

# Create dangling symlinks (pointing to old pre-reorganization locations)
ln -sf /app/project/network/lib/libnetwork.a lib/libnetwork.a
ln -sf /app/project/crypto/lib/libcrypto.a lib/libcrypto.a
ln -sf /app/project/auth/lib/libauth.a lib/libauth.a
ln -sf /app/project/storage/lib/libstorage.a lib/libstorage.a
ln -sf /app/project/api/lib/libapi.a lib/libapi.a
ln -sf /app/project/plugins/lib/libplugins.a lib/libplugins.a
ln -sf /app/project/legacy_compat/lib/liblegacy_compat.a lib/liblegacy_compat.a
ln -sf /app/project/scheduler/lib/libscheduler.a lib/libscheduler.a
ln -sf /app/project/logging_mod/lib/liblogging.a lib/liblogging.a
ln -sf /app/project/utils/lib/libutils.a lib/libutils.a
ln -sf /app/project/core/lib/libcore.a lib/libcore.a
ln -sf /app/project/config/lib/libconfig.a lib/libconfig.a

echo "Environment setup complete - dangling symlinks created"
