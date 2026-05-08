The 2D particle collision simulator at `/app/src/main.rs` reads an initial state from `/app/particles.json`, runs a fixed number of time steps, and writes position histories to `/app/output/trajectories.json` and aggregate stats to `/app/output/stats.json`. Build it with `cd /app && cargo build --release`, run with `./target/release/particle_sim`.

It uses a spatial hash grid for broad-phase collision detection, then checks particle pairs in the same cell for actual overlap. There are bugs in both the physics and the data structures.

The grid cell index calculation doesn't account for negative coordinates. Particles near or below the origin get mapped to wrong cells, causing missed collisions. The simulation domain is [-50, 50] x [-50, 50] but the grid indexing assumes everything is positive.

Elastic collision response just swaps velocities between the two particles. That's only correct when masses are equal. The general formula for elastic collision in 2D is v1' = v1 - (2*m2/(m1+m2)) * dot(v1-v2, x1-x2) / |x1-x2|^2 * (x1-x2), and the symmetric version for v2.

The integration loop updates velocity before position in each step. This ordering causes systematic energy drift. Position should be updated first using the current velocity, then velocity updated from collisions and boundary reflections.

After computing collision response, overlapping particles aren't pushed apart. They stay overlapping and trigger repeated collisions on subsequent frames, causing them to stick together and vibrate. Post-collision, particles need to be separated along the collision normal so they're just touching.

The kinetic energy calculation computes 0.5 * m * |v| instead of 0.5 * m * |v|^2. The velocity magnitude needs to be squared.

Wall reflection negates both vx and vy regardless of which wall was hit. Hitting the left or right boundary should only flip vx; hitting top or bottom should only flip vy.

The config and initial state are in `/app/particles.json`. After everything is fixed, total kinetic energy should stay within 1% of the initial value across the full simulation, no particles should leave the domain, and `stats.json` should report `total_energy`, `total_momentum`, and `collision_count`.
