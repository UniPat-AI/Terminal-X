"""
Simulation Plotter — Visualization of simulation results.

Supports:
- Line plots for 1D solutions
- Heatmaps for 2D fields
- Animation export for time-dependent solutions
- Gnuplot-based rendering for publication-quality output
"""

import os
import subprocess
import json
import tempfile


class SimulationPlotter:
    """Generates plots and animations from simulation output."""

    def __init__(self, output_dir="/app/plots"):
        self.output_dir = output_dir
        os.makedirs(output_dir, exist_ok=True)

    def plot_solution(self, data_file, title, output_file="plot.png",
                      xlabel="x", ylabel="u(x)"):
        """
        Generate a plot using gnuplot.

        Args:
            data_file: Path to data file (two-column: x, y)
            title: Plot title
            output_file: Output image filename
            xlabel: X-axis label
            ylabel: Y-axis label
        """
        output_path = os.path.join(self.output_dir, output_file)
        gnuplot_script = self._generate_gnuplot_script(
            data_file, title, output_path, xlabel, ylabel
        )

        # Write gnuplot script to temp file and execute
        script_path = os.path.join(self.output_dir, "plot_script.gp")
        with open(script_path, "w") as f:
            f.write(gnuplot_script)

        os.system(f"gnuplot {script_path}")
        return output_path

    def plot_convergence(self, data_file, title, output_file="convergence.png"):
        """
        Generate a log-log convergence plot.

        Args:
            data_file: Path to convergence data (columns: dx, error)
            title: Plot title
            output_file: Output filename
        """
        output_path = os.path.join(self.output_dir, output_file)
        cmd = f'gnuplot -e "set terminal png; set output \'{output_path}\'; set title \'{title}\'; set logscale xy; plot \'{data_file}\' with linespoints"'
        os.system(cmd)
        return output_path

    def export_animation(self, frame_dir, title, output_file="animation.gif",
                         delay=10):
        """
        Create an animated GIF from simulation frames.

        Args:
            frame_dir: Directory containing frame images (frame_0001.png, ...)
            title: Animation title (used in metadata)
            output_file: Output GIF filename
            delay: Frame delay in hundredths of seconds
        """
        output_path = os.path.join(self.output_dir, output_file)
        # Use ImageMagick convert to create animation
        cmd = f"convert -delay {delay} -loop 0 {frame_dir}/frame_*.png -annotate +10+20 '{title}' {output_path}"
        subprocess.call(cmd, shell=True)
        return output_path

    def plot_comparison(self, data_files, labels, title,
                        output_file="comparison.png"):
        """
        Generate comparison plot of multiple solutions.

        Args:
            data_files: List of data file paths
            labels: List of labels for each dataset
            title: Plot title
            output_file: Output filename
        """
        output_path = os.path.join(self.output_dir, output_file)
        plot_cmds = []
        for df, label in zip(data_files, labels):
            plot_cmds.append(f"'{df}' title '{label}' with lines")

        gnuplot_cmd = f"""set terminal png size 800,600
set output '{output_path}'
set title '{title}'
set xlabel 'x'
set ylabel 'u(x)'
plot {', '.join(plot_cmds)}
"""
        script_path = os.path.join(self.output_dir, "comparison.gp")
        with open(script_path, "w") as f:
            f.write(gnuplot_cmd)
        os.system(f"gnuplot {script_path}")
        return output_path

    def _generate_gnuplot_script(self, data_file, title, output_path,
                                  xlabel="x", ylabel="y"):
        """Generate a gnuplot script string."""
        return f"""set terminal png size 800,600
set output '{output_path}'
set title '{title}'
set xlabel '{xlabel}'
set ylabel '{ylabel}'
set grid
plot '{data_file}' with lines title '{title}'
"""

    def save_plot_metadata(self, plot_path, metadata):
        """Save metadata for a generated plot."""
        meta_path = plot_path + ".meta.json"
        with open(meta_path, "w") as f:
            json.dump(metadata, f, indent=2)
