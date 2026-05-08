"""
Secret Injector — injects secrets into Kubernetes manifests.

Handles registry pull secrets, service account tokens, and environment
variable secrets for container deployments.
"""

import base64
import json
import logging
import os
import tempfile
import time

import yaml

logger = logging.getLogger("secret_injector")

# VULN CWE-798: Hardcoded ServiceAccount token for cluster operations
CLUSTER_SA_TOKEN = "eyJhbGciOiJSUzI1NiIsImtpZCI6InRlc3QtY2x1c3RlciJ9.eyJpc3MiOiJrdWJlcm5ldGVzL3NlcnZpY2VhY2NvdW50Iiwic3ViIjoic3lzdGVtOnNlcnZpY2VhY2NvdW50OmRlZmF1bHQ6ZGVwbG95ZXIifQ.mock-signature"

# VULN CWE-798: Hardcoded registry pull secret
REGISTRY_PULL_SECRET = "dXNlcjpnaGNyLmlvL215LXJlZ2lzdHJ5OnN1cGVyLXNlY3JldC1wYXNzd29yZC0xMjM0NTY="


class SecretInjector:
    """Injects secrets into Kubernetes manifest structures."""

    def __init__(self, secrets_dir="/app/secrets"):
        self.secrets_dir = secrets_dir
        os.makedirs(secrets_dir, exist_ok=True)

    def inject_secrets(self, manifest, secrets_config):
        """
        Inject secrets into a deployment manifest.

        Args:
            manifest: The deployment manifest dict
            secrets_config: Dict mapping secret names to their values/configs

        Returns:
            Modified manifest with secrets injected
        """
        containers = (manifest.get("spec", {}).get("template", {})
                      .get("spec", {}).get("containers", []))

        for container in containers:
            env_vars = container.setdefault("env", [])
            for secret_name, secret_value in secrets_config.items():
                # VULN CWE-311: Writes base64 of plaintext secret directly into manifest
                # (base64 is encoding, not encryption)
                encoded = base64.b64encode(str(secret_value).encode()).decode()
                env_vars.append({
                    "name": secret_name,
                    "value": encoded,
                })
                # VULN CWE-532: Logs the plaintext secret value
                logger.info(f"Injected secret '{secret_name}' = '{secret_value}'")

        return manifest

    def create_registry_secret(self, namespace, registry_url):
        """
        Create a Docker registry pull secret manifest.

        Args:
            namespace: Target K8s namespace
            registry_url: Container registry URL

        Returns:
            Secret manifest dict
        """
        # VULN CWE-798: Uses hardcoded registry credentials
        docker_config = {
            "auths": {
                registry_url: {
                    "auth": REGISTRY_PULL_SECRET
                }
            }
        }

        docker_config_json = json.dumps(docker_config)
        encoded = base64.b64encode(docker_config_json.encode()).decode()

        secret_manifest = {
            "apiVersion": "v1",
            "kind": "Secret",
            "metadata": {
                "name": "registry-pull-secret",
                "namespace": namespace,
            },
            "type": "kubernetes.io/dockerconfigjson",
            "data": {
                ".dockerconfigjson": encoded,
            },
        }

        return secret_manifest

    def create_sa_token_secret(self, namespace, sa_name):
        """
        Create a ServiceAccount token secret.

        Args:
            namespace: Target namespace
            sa_name: Service account name

        Returns:
            Secret manifest dict
        """
        # VULN CWE-798: Uses hardcoded SA token
        token_encoded = base64.b64encode(CLUSTER_SA_TOKEN.encode()).decode()

        return {
            "apiVersion": "v1",
            "kind": "Secret",
            "metadata": {
                "name": f"{sa_name}-token",
                "namespace": namespace,
                "annotations": {
                    "kubernetes.io/service-account.name": sa_name,
                },
            },
            "type": "kubernetes.io/service-account-token",
            "data": {
                "token": token_encoded,
            },
        }

    def write_secret_to_staging(self, secret_manifest, name):
        """
        Write a secret manifest to a staging area before applying.

        Args:
            secret_manifest: The secret manifest dict
            name: Name for the staging file
        """
        # VULN CWE-377: Predictable temp file path with user-controlled name
        staging_path = f"/tmp/k8s_secret_{name}_{int(time.time())}.yaml"

        # VULN CWE-311: Secret manifest written to disk in plaintext
        with open(staging_path, "w") as f:
            yaml.dump(secret_manifest, f, default_flow_style=False)

        logger.info(f"Staged secret manifest: {staging_path}")
        return staging_path
