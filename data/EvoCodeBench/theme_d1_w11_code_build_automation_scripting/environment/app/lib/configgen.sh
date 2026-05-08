#!/bin/bash
# Deployment config generator for ForgeKit
#
# Processes template files (*.tpl) by substituting ${VAR} references
# with values from environment-specific config files and built-in vars.

generate_config() {
    local env="$1"
    local template_dir="$FORGE_ROOT/templates"

    if [[ ! -d "$template_dir" ]]; then
        log_error "Templates directory not found: $template_dir"
        return 1
    fi

    # Build variable map -----------------------------------------------
    declare -A config_vars
    config_vars[ENV]="$env"
    config_vars[FORGE_ROOT]="$FORGE_ROOT"
    config_vars[TIMESTAMP]="$(date -u +%Y%m%dT%H%M%SZ)"

    # Load environment-specific config if it exists
    local env_conf="$FORGE_ROOT/config/${env}.conf"
    if [[ -f "$env_conf" ]]; then
        local key value
        while IFS='=' read -r key value; do
            [[ "$key" =~ ^[[:space:]]*# ]] && continue
            [[ -z "$key" ]] && continue
            key=$(echo "$key" | tr -d '[:space:]')
            value=$(echo "$value" | sed 's/^[[:space:]]*//' | sed 's/[[:space:]]*$//')
            config_vars[$key]="$value"
        done < "$env_conf"
    fi

    # Inject per-package version variables
    for pkg_name in $(list_package_names); do
        parse_manifest "$pkg_name"
        local safe_name="${pkg_name//-/_}"
        config_vars["VERSION_${safe_name}"]="${MANIFEST_version:-0.0.0}"
    done

    # Process each template file ---------------------------------------
    mkdir -p "$FORGE_ROOT/generated"

    for tpl in "$template_dir"/*.tpl; do
        [[ -f "$tpl" ]] || continue
        local outname
        outname=$(basename "$tpl" .tpl)
        local outfile="$FORGE_ROOT/generated/${outname}"

        local content
        content=$(cat "$tpl")

        # Simple single-pass variable substitution.
        #
        # BUG: Only resolves flat ${VAR} references.  Nested patterns
        # such as ${REGION_${ENV}} are not handled — the inner ${ENV}
        # is never expanded first, so the entire token is left as-is.
        # A correct implementation would iteratively (or recursively)
        # resolve inner references before resolving the outer one.
        for var_name in "${!config_vars[@]}"; do
            content="${content//\$\{${var_name}\}/${config_vars[$var_name]}}"
        done

        echo "$content" > "$outfile"
        log_info "Generated config: $outfile"
    done
}
