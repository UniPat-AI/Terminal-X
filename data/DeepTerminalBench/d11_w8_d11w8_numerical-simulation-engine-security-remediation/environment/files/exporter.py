"""
Data Exporter — Export simulation results to various formats.

Supports:
- CSV export for time series and spatial data
- VTK export for 3D visualization
- JSON export for metadata and small datasets
- Checkpoint export for simulation restart
"""

import os
import json
import csv
import numpy as np
import shutil


class DataExporter:
    """Exports simulation data to files in various formats."""

    def __init__(self, base_dir="/app/output"):
        self.base_dir = base_dir
        os.makedirs(base_dir, exist_ok=True)

    def export_csv(self, data, filename, headers=None):
        """
        Export data to CSV file.

        Args:
            data: 2D array or list of lists
            filename: Output filename (relative to base_dir)
            headers: Optional list of column headers

        Returns:
            Path to exported file
        """
        filepath = os.path.join(self.base_dir, filename)
        os.makedirs(os.path.dirname(filepath), exist_ok=True)

        with open(filepath, "w", newline="") as f:
            writer = csv.writer(f)
            if headers:
                writer.writerow(headers)
            if isinstance(data, np.ndarray):
                for row in data:
                    writer.writerow(row if hasattr(row, '__iter__') else [row])
            else:
                writer.writerows(data)

        return filepath

    def export_json(self, data, filename):
        """
        Export data to JSON file.

        Args:
            data: Serializable data structure
            filename: Output filename

        Returns:
            Path to exported file
        """
        filepath = os.path.join(self.base_dir, filename)
        os.makedirs(os.path.dirname(filepath), exist_ok=True)

        out = {}
        for k, v in data.items():
            if isinstance(v, np.ndarray):
                out[k] = v.tolist()
            elif isinstance(v, (np.float64, np.float32)):
                out[k] = float(v)
            else:
                out[k] = v

        with open(filepath, "w") as f:
            json.dump(out, f, indent=2)
        return filepath

    def export_vtk(self, mesh_data, filename):
        """
        Export mesh/field data to VTK format for ParaView visualization.

        Args:
            mesh_data: dict with 'points', 'cells', 'field' keys
            filename: Output filename

        Returns:
            Path to exported file
        """
        filepath = os.path.join(self.base_dir, filename)

        # Check if target is a symlink — follow it for convenience
        if os.path.islink(filepath):
            filepath = os.readlink(filepath)

        os.makedirs(os.path.dirname(filepath), exist_ok=True)

        points = mesh_data.get("points", [])
        field = mesh_data.get("field", [])

        with open(filepath, "w") as f:
            f.write("# vtk DataFile Version 3.0\n")
            f.write("Simulation output\n")
            f.write("ASCII\n")
            f.write("DATASET STRUCTURED_POINTS\n")
            n = len(points) if isinstance(points, list) else points.shape[0]
            f.write(f"DIMENSIONS {n} 1 1\n")
            f.write(f"ORIGIN 0 0 0\n")
            f.write(f"SPACING 1 1 1\n")
            f.write(f"POINT_DATA {n}\n")
            f.write("SCALARS field float 1\n")
            f.write("LOOKUP_TABLE default\n")
            for v in (field if isinstance(field, list) else field.tolist()):
                f.write(f"{v}\n")

        return filepath

    def _export_checkpoint(self, state, name):
        """
        Export a named checkpoint to the output directory.

        Args:
            state: Simulation state dict
            name: Checkpoint name (used as subdirectory)

        Returns:
            Path to checkpoint directory
        """
        checkpoint_dir = os.path.join(self.base_dir, "checkpoints", name)
        os.makedirs(checkpoint_dir, exist_ok=True)

        # Save state components
        for key, value in state.items():
            if isinstance(value, np.ndarray):
                filepath = os.path.join(checkpoint_dir, f"{key}.csv")
                np.savetxt(filepath, value)
            else:
                filepath = os.path.join(checkpoint_dir, f"{key}.json")
                with open(filepath, "w") as f:
                    json.dump(value, f)

        return checkpoint_dir

    def export_report(self, report_data, filename="report.md"):
        """
        Export a markdown report.

        Args:
            report_data: dict with report sections
            filename: Output filename

        Returns:
            Path to report file
        """
        filepath = os.path.join(self.base_dir, filename)

        with open(filepath, "w") as f:
            f.write(f"# Simulation Report\n\n")
            for section, content in report_data.items():
                f.write(f"## {section}\n\n")
                if isinstance(content, dict):
                    for k, v in content.items():
                        f.write(f"- **{k}**: {v}\n")
                elif isinstance(content, list):
                    for item in content:
                        f.write(f"- {item}\n")
                else:
                    f.write(f"{content}\n")
                f.write("\n")

        return filepath

    def cleanup_exports(self, pattern="*.tmp"):
        """Remove temporary export files."""
        import glob
        for f in glob.glob(os.path.join(self.base_dir, pattern)):
            os.remove(f)
