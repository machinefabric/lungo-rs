//! Five bodies pulling on each other.

#[derive(Clone, Copy)]
pub struct Body {
    x: f64,
    y: f64,
    z: f64,
    vx: f64,
    vy: f64,
    vz: f64,
    m: f64,
}

fn pull(dt: f64, b: Body, o: &Body) -> Body {
    let dx = b.x - o.x;
    let dy = b.y - o.y;
    let dz = b.z - o.z;
    let d2 = dx * dx + dy * dy + dz * dz + 0.01;
    let mag = dt / (d2 * d2.sqrt());
    Body { vx: b.vx - dx * o.m * mag, vy: b.vy - dy * o.m * mag, vz: b.vz - dz * o.m * mag, ..b }
}

fn step(dt: f64, bodies: &[Body; 5]) -> [Body; 5] {
    let mut next = *bodies;
    let mut i = 0;
    while i < 5 {
        let mut b = bodies[i];
        let mut j = 0;
        while j < 5 {
            b = pull(dt, b, &bodies[j]);
            j += 1;
        }
        next[i] = Body { x: b.x + dt * b.vx, y: b.y + dt * b.vy, z: b.z + dt * b.vz, ..b };
        i += 1;
    }
    next
}

const fn body(x: f64, y: f64, z: f64, vx: f64, vy: f64, vz: f64, m: f64) -> Body {
    Body { x, y, z, vx, vy, vz, m }
}

pub fn run(n: u64) -> (u64, [u64; 5]) {
    let mut bodies = [
        body(0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 39.5),
        body(4.84, -1.16, -0.10, 0.6, 2.8, -0.02, 0.037),
        body(8.34, 4.12, -0.4, -1.01, 1.8, 0.008, 0.011),
        body(12.89, -15.11, -0.22, 1.08, 0.86, -0.01, 0.0017),
        body(15.37, -25.9, 0.179, 0.979, 0.594, -0.034, 0.002),
    ];
    let mut left = n;
    while left > 0 {
        bodies = step(0.01, &bodies);
        left -= 1;
    }
    let mut energy = 0.0;
    let mut xs = [0u64; 5];
    let mut i = 0;
    while i < 5 {
        let b = &bodies[i];
        energy = energy + 0.5 * b.m * (b.vx * b.vx + b.vy * b.vy + b.vz * b.vz);
        xs[i] = b.x.to_bits();
        i += 1;
    }
    (energy.to_bits(), xs)
}
