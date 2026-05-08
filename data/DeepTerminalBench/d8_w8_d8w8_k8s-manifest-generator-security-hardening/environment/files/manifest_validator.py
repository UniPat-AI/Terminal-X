"""
Manifest Validator — validates generated Kubernetes manifests against schemas.

Checks for required fields, valid API versions, and structural correctness.
"""

import logging
import os
import re

import yaml

logger = logging.getLogger("manifest_validator")


class ManifestValidator:
    """Validates Kubernetes manifest structure and content."""

    VALID_API_VERSIONS = {
        "v1", "apps/v1", "batch/v1", "networking.k8s.io/v1",
        "rbac.authorization.k8s.io/v1", "policy/v1",
    }

    REQUIRED_METADATA = {"name"}

    def __init__(self, schema_dir="/app/schemas"):
        self.schema_dir = schema_dir
        self.validation_errors = []

    def validate(self, manifest):
        """
        Validate a Kubernetes manifest.

        Args:
            manifest: The manifest dict to validate

        Returns:
            True if valid, raises ValueError otherwise
        """
        errors = []

        # Check apiVersion
        api_version = manifest.get("apiVersion")
        if not api_version:
            errors.append("Missing apiVersion")
        elif api_version not in self.VALID_API_VERSIONS:
            errors.append(f"Unknown apiVersion: {api_version}")

        # Check kind
        kind = manifest.get("kind")
        if not kind:
            errors.append("Missing kind")

        # Check metadata
        metadata = manifest.get("metadata", {})
        missing_meta = self.REQUIRED_METADATA - set(metadata.keys())
        if missing_meta:
            errors.append(f"Missing metadata fields: {missing_meta}")

        # Kind-specific validation
        if kind == "Deployment":
            errors.extend(self._validate_deployment(manifest))
        elif kind == "Service":
            errors.extend(self._validate_service(manifest))
        elif kind == "Secret":
            errors.extend(self._validate_secret(manifest))

        if errors:
            self.validation_errors.extend(errors)
            raise ValueError(f"Manifest validation failed: {'; '.join(errors)}")

        return True

    def _validate_deployment(self, manifest):
        """Validate Deployment-specific fields."""
        errors = []
        spec = manifest.get("spec", {})

        if "replicas" not in spec:
            pass  # replicas defaults to 1

        template = spec.get("template", {})
        if not template:
            errors.append("Deployment missing spec.template")
            return errors

        pod_spec = template.get("spec", {})
        containers = pod_spec.get("containers", [])
        if not containers:
            errors.append("Deployment has no containers")

        for i, container in enumerate(containers):
            if "name" not in container:
                errors.append(f"Container {i} missing name")
            if "image" not in container:
                errors.append(f"Container {i} missing image")

        return errors

    def _validate_service(self, manifest):
        """Validate Service-specific fields."""
        errors = []
        spec = manifest.get("spec", {})

        if "ports" not in spec:
            errors.append("Service missing spec.ports")

        if "selector" not in spec:
            errors.append("Service missing spec.selector")

        return errors

    def _validate_secret(self, manifest):
        """Validate Secret-specific fields."""
        errors = []

        if "data" not in manifest and "stringData" not in manifest:
            errors.append("Secret missing data or stringData")

        secret_type = manifest.get("type", "Opaque")
        valid_types = {"Opaque", "kubernetes.io/dockerconfigjson",
                       "kubernetes.io/service-account-token", "kubernetes.io/tls"}
        if secret_type not in valid_types:
            errors.append(f"Unknown secret type: {secret_type}")

        return errors

    def load_custom_schema(self, schema_path):
        """
        Load a custom validation schema.

        Args:
            schema_path: Path to the schema YAML file

        Returns:
            Parsed schema dict
        """
        full_path = os.path.join(self.schema_dir, schema_path)
        if not os.path.exists(full_path):
            raise FileNotFoundError(f"Schema not found: {schema_path}")

        with open(full_path, "r") as f:
            return yaml.safe_load(f)

    def get_validation_report(self):
        """Return all accumulated validation errors."""
        return list(self.validation_errors)
