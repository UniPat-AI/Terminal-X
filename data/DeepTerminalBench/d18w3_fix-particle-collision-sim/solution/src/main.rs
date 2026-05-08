use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::fs;

#[derive(Deserialize)]
struct Config {
    domain: Domain,
    simulation: SimConfig,
    particles: Vec<ParticleInit>,
}

#[derive(Deserialize)]
struct Domain {
    x_min: f64,
    x_max: f64,
    y_min: f64,
    y_max: f64,
}

#[derive(Deserialize)]
struct SimConfig {
    dt: f64,
    num_steps: usize,
    grid_cell_size: f64,
    record_interval: usize,
}

#[derive(Deserialize)]
struct ParticleInit {
    id: usize,
    x: f64,
    y: f64,
    vx: f64,
    vy: f64,
    mass: f64,
    radius: f64,
}

#[derive(Clone)]
struct Particle {
    id: usize,
    x: f64,
    y: f64,
    vx: f64,
    vy: f64,
    mass: f64,
    radius: f64,
}

#[derive(Serialize)]
struct TrajectoryEntry {
    step: usize,
    particles: Vec<ParticleState>,
}

#[derive(Serialize)]
struct ParticleState {
    id: usize,
    x: f64,
    y: f64,
    vx: f64,
    vy: f64,
}

#[derive(Serialize)]
struct Stats {
    initial_energy: f64,
    final_energy: f64,
    energy_drift_pct: f64,
    total_momentum_x: f64,
    total_momentum_y: f64,
    collision_count: usize,
    particles_in_bounds: usize,
    total_particles: usize,
}

// FIX 1: Grid cell index handles negative coordinates with offset
fn get_cell(x: f64, y: f64, cell_size: f64) -> (i64, i64) {
    let cx = (x / cell_size).floor() as i64;
    let cy = (y / cell_size).floor() as i64;
    (cx, cy)
}

// FIX 5: Kinetic energy uses v^2
fn kinetic_energy(particles: &[Particle]) -> f64 {
    particles.iter().map(|p| {
        let v_sq = p.vx * p.vx + p.vy * p.vy;
        0.5 * p.mass * v_sq
    }).sum()
}

fn total_momentum(particles: &[Particle]) -> (f64, f64) {
    let px: f64 = particles.iter().map(|p| p.mass * p.vx).sum();
    let py: f64 = particles.iter().map(|p| p.mass * p.vy).sum();
    (px, py)
}

fn main() {
    let config_str = fs::read_to_string("/app/particles.json")
        .expect("Cannot read particles.json");
    let config: Config = serde_json::from_str(&config_str)
        .expect("Cannot parse particles.json");

    let mut particles: Vec<Particle> = config.particles.iter().map(|p| Particle {
        id: p.id, x: p.x, y: p.y, vx: p.vx, vy: p.vy,
        mass: p.mass, radius: p.radius,
    }).collect();

    let dt = config.simulation.dt;
    let num_steps = config.simulation.num_steps;
    let cell_size = config.simulation.grid_cell_size;
    let record_interval = config.simulation.record_interval;
    let domain = &config.domain;

    let initial_energy = kinetic_energy(&particles);
    let mut collision_count: usize = 0;
    let mut trajectories: Vec<TrajectoryEntry> = Vec::new();

    trajectories.push(record_state(0, &particles));

    for step in 1..=num_steps {
        // FIX 3: Update position FIRST, then handle collisions/boundaries
        for p in particles.iter_mut() {
            p.x += p.vx * dt;
            p.y += p.vy * dt;
        }

        // Handle boundaries
        handle_boundaries(&mut particles, domain);

        // Handle collisions
        collision_count += handle_collisions(&mut particles, cell_size);

        if step % record_interval == 0 {
            trajectories.push(record_state(step, &particles));
        }
    }

    let final_energy = kinetic_energy(&particles);
    let energy_drift = if initial_energy > 0.0 {
        ((final_energy - initial_energy) / initial_energy * 100.0).abs()
    } else {
        0.0
    };
    let (mom_x, mom_y) = total_momentum(&particles);
    let in_bounds = particles.iter().filter(|p| {
        p.x >= domain.x_min && p.x <= domain.x_max &&
        p.y >= domain.y_min && p.y <= domain.y_max
    }).count();

    let stats = Stats {
        initial_energy,
        final_energy,
        energy_drift_pct: energy_drift,
        total_momentum_x: mom_x,
        total_momentum_y: mom_y,
        collision_count,
        particles_in_bounds: in_bounds,
        total_particles: particles.len(),
    };

    fs::create_dir_all("/app/output").expect("Cannot create output dir");
    let traj_json = serde_json::to_string_pretty(&trajectories).unwrap();
    fs::write("/app/output/trajectories.json", traj_json).unwrap();
    let stats_json = serde_json::to_string_pretty(&stats).unwrap();
    fs::write("/app/output/stats.json", stats_json).unwrap();

    println!("Particle simulation complete.");
}

fn record_state(step: usize, particles: &[Particle]) -> TrajectoryEntry {
    TrajectoryEntry {
        step,
        particles: particles.iter().map(|p| ParticleState {
            id: p.id, x: p.x, y: p.y, vx: p.vx, vy: p.vy,
        }).collect(),
    }
}

fn handle_collisions(particles: &mut Vec<Particle>, cell_size: f64) -> usize {
    let n = particles.len();
    let mut count = 0;

    // Build spatial grid (FIX 1: floor() handles negative coords correctly)
    let mut grid: HashMap<(i64, i64), Vec<usize>> = HashMap::new();
    for i in 0..n {
        let (cx, cy) = get_cell(particles[i].x, particles[i].y, cell_size);
        grid.entry((cx, cy)).or_default().push(i);
    }

    let mut processed = vec![vec![false; n]; n];
    for (&(cx, cy), indices) in &grid {
        let mut neighbors = Vec::new();
        for dx in -1..=1_i64 {
            for dy in -1..=1_i64 {
                if let Some(cell_indices) = grid.get(&(cx + dx, cy + dy)) {
                    neighbors.extend(cell_indices);
                }
            }
        }

        for &i in indices {
            for &j in &neighbors {
                if i >= j || processed[i][j] {
                    continue;
                }
                processed[i][j] = true;

                let dx = particles[j].x - particles[i].x;
                let dy = particles[j].y - particles[i].y;
                let dist_sq = dx * dx + dy * dy;
                let dist = dist_sq.sqrt();
                let min_dist = particles[i].radius + particles[j].radius;

                if dist < min_dist && dist > 1e-10 {
                    // FIX 2: Proper elastic collision for arbitrary masses
                    let nx = dx / dist;
                    let ny = dy / dist;

                    let dvx = particles[i].vx - particles[j].vx;
                    let dvy = particles[i].vy - particles[j].vy;
                    let dvn = dvx * nx + dvy * ny;

                    // Only collide if particles are approaching
                    if dvn > 0.0 {
                        let m1 = particles[i].mass;
                        let m2 = particles[j].mass;
                        let factor = 2.0 * dvn / (m1 + m2);

                        particles[i].vx -= factor * m2 * nx;
                        particles[i].vy -= factor * m2 * ny;
                        particles[j].vx += factor * m1 * nx;
                        particles[j].vy += factor * m1 * ny;

                        // FIX 4: Separate overlapping particles
                        let overlap = min_dist - dist;
                        let sep = overlap / 2.0 + 0.001;
                        particles[i].x -= sep * nx;
                        particles[i].y -= sep * ny;
                        particles[j].x += sep * nx;
                        particles[j].y += sep * ny;

                        count += 1;
                    }
                }
            }
        }
    }

    count
}

// FIX 6: Only negate the perpendicular velocity component
fn handle_boundaries(particles: &mut Vec<Particle>, domain: &Domain) {
    for p in particles.iter_mut() {
        if p.x - p.radius < domain.x_min {
            p.x = domain.x_min + p.radius;
            p.vx = p.vx.abs();
        } else if p.x + p.radius > domain.x_max {
            p.x = domain.x_max - p.radius;
            p.vx = -p.vx.abs();
        }

        if p.y - p.radius < domain.y_min {
            p.y = domain.y_min + p.radius;
            p.vy = p.vy.abs();
        } else if p.y + p.radius > domain.y_max {
            p.y = domain.y_max - p.radius;
            p.vy = -p.vy.abs();
        }
    }
}
