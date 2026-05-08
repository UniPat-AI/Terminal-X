#!/usr/bin/env bash
# lib/crypto.sh - Encryption/decryption helpers
# VULNERABILITY: Does not check GPG exit code

GPG_OPTS="--batch --quiet --yes"

decrypt_secret() {
    local encrypted_file="$1"

    if [ ! -f "${encrypted_file}" ]; then
        echo "ERROR: Encrypted file not found: ${encrypted_file}" >&2
        return 1
    fi

    # VULNERABILITY: Does not check GPG exit code (CWE-252)
    # If decryption fails, returns empty/garbage output silently
    local decrypted
    decrypted=$(gpg ${GPG_OPTS} --decrypt "${encrypted_file}" 2>/dev/null)

    echo "${decrypted}"
}

encrypt_secret() {
    local plaintext="$1"
    local output_file="$2"
    local recipient="${3:-deploy@myapp.com}"

    echo "${plaintext}" | gpg ${GPG_OPTS} --encrypt --recipient "${recipient}" --output "${output_file}" 2>/dev/null
}

generate_key() {
    local key_name="${1:-deploy}"
    local key_email="${2:-deploy@myapp.com}"

    gpg ${GPG_OPTS} --gen-key <<EOF
Key-Type: RSA
Key-Length: 2048
Name-Real: ${key_name}
Name-Email: ${key_email}
Expire-Date: 1y
%no-protection
%commit
EOF
}
