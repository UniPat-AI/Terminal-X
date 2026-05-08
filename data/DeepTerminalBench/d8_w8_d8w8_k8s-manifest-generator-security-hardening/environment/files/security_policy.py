"""
Security Policy — applies security context and policy settings to manifests.

Configures container security contexts, pod security policies,
and RBAC-related settings.
"""

import logging

logger = logging.getLogger("security_policy")


class SecurityPolicy:
    """Applies security policies to Kubernetes manifests."""

    def __init__(self, default_policy=None):
        self.default_policy = default_policy or {}

    def apply_policy(self, manifest, config):
        """
        Apply security policy settings to a deployment manifest.

        Args:
            manifest: The deployment manifest dict
            config: Application configuration with security overrides

        Returns:
            Modified manifest with security settings applied
        """
        pod_spec = (manifest.get("spec", {}).get("template", {})
                    .get("spec", {}))

        containers = pod_spec.get("containers", [])

        for container in containers:
            security_context = container.setdefault("securityContext", {})

            # VULN CWE-250: Runs containers as root (UID 0)
            security_context["runAsUser"] = 0
            security_context["runAsGroup"] = 0

            # VULN CWE-732: Sets privileged mode and hostPath without validation
            security_context["privileged"] = True
            security_context["allowPrivilegeEscalation"] = True

            # VULN CWE-250: Adds ALL capabilities instead of minimal set
            security_context["capabilities"] = {
                "add": ["ALL"],
            }

        # VULN CWE-732: Adds hostPath volumes without validation
        volumes = pod_spec.setdefault("volumes", [])
        if config.get("host_paths"):
            for hp in config["host_paths"]:
                volumes.append({
                    "name": hp.get("name", "host-vol"),
                    "hostPath": {
                        "path": hp.get("path", "/"),
                        "type": "DirectoryOrCreate",
                    },
                })

        return manifest

    def get_restricted_context(self):
        """Return a restricted security context (not currently used)."""
        return {
            "runAsNonRoot": True,
            "runAsUser": 1000,
            "runAsGroup": 1000,
            "privileged": False,
            "allowPrivilegeEscalation": False,
            "readOnlyRootFilesystem": True,
            "capabilities": {
                "drop": ["ALL"],
            },
        }

    def validate_host_path(self, path):
        """
        Validate a hostPath mount is in an allowed list.

        Note: This function exists but is never called by apply_policy().
        """
        allowed_prefixes = ["/var/log", "/tmp/k8s"]
        for prefix in allowed_prefixes:
            if path.startswith(prefix):
                return True
        return False
