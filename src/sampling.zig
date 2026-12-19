const std = @import("std");

const math = @import("math.zig");
const rand = @import("random.zig");
const geom = @import("geometry.zig");
const prim = @import("geometry_primitives.zig");

const add = math.add;
const sub = math.sub;
const mul = math.mul;
const dot = math.dot;
const mag = math.mag;
const div = math.div;
const Vec3 = math.Vec3;
const cross = math.cross;
const normalize = math.normalize;

const assert = std.debug.assert;

/// Generates an arbitrary set of local coordinate axes such that the input normal vector is on the
/// z-axis, all axes are normalized, and the coordinate system is right-handed.
/// NOTE: The input normal vector MUST be normalized for correct results.
pub fn buildCoordinateAxes(n: Vec3) struct { Vec3, Vec3, Vec3 } {
    assert(std.math.approxEqRel(f32, mag(n), 1.0, 4.0 * math.eps));
    const z: Vec3 = n;
    const y: Vec3 = normalize(cross(z, if (@abs(z[0]) < 0.9) math.unit_x else math.unit_y));
    const x: Vec3 = cross(y, z);
    return .{ x, y, z };
}

test "buildLocalCoordinateAxes --- is right handed" {
    const x, const y, const z = buildCoordinateAxes(
        normalize(@as(Vec3, .{ -1.0, 2.71, 3.14 })),
    );
    try std.testing.expectApproxEqRel(1.0, dot(cross(x, y), z), 4.0 * math.eps);
}

test "buildLocalCoordinateAxes --- is normalized" {
    const x, const y, const z = buildCoordinateAxes(
        normalize(@as(Vec3, .{ -1.0, 2.71, 3.14 })),
    );
    try std.testing.expectApproxEqRel(1.0, mag(x), 4.0 * math.eps);
    try std.testing.expectApproxEqRel(1.0, mag(y), 4.0 * math.eps);
    try std.testing.expectApproxEqRel(1.0, mag(z), 4.0 * math.eps);
}

pub const Sample = struct {
    dir: Vec3,
    p: f32,
};

inline fn sampleCone(cos_angle: f32, rng: *rand.PCGHash) Sample {
    const tpi: f32 = comptime 2.0 * std.math.pi;
    const omc: f32 = 1.0 - cos_angle;
    const phi: f32 = tpi * rng.float32();
    const cth: f32 = 1.0 - (rng.float32() * omc);
    const sth: f32 = @sqrt(@max(1.0 - cth * cth, 0.0));
    const cph: f32 = @cos(phi);
    const sph: f32 = @sin(phi);
    return .{ .dir = .{ sth * cph, sth * sph, cth }, .p = 1.0 / (tpi * omc) };
}

pub fn sampleSphereLight(p: Vec3, s: prim.Sphere, rng: *rand.PCGHash) Sample {
    const ptoc: Vec3 = sub(s.c, p);
    const samp: Sample = sampleCone(@sqrt(@max(1.0 - ((s.r * s.r) / dot(ptoc, ptoc)), 0.0)), rng);
    const x, const y, const z = buildCoordinateAxes(normalize(ptoc));
    return .{
        .dir = add(add(mul(x, samp.dir[0]), mul(y, samp.dir[1])), mul(z, samp.dir[2])),
        .p = samp.p,
    };
}

/// For the sampling process of a single sphere light, finds the probability density of a given
/// sample direction.
///   This density is only non-zero when when the cosine of the angle subtended by the sphere from
///   the perspective of the point is smaller than the cosine of the given direction (with respect
///   to the vector between the sphere center and vantage point).
pub fn probSphereLight(d: Vec3, p: Vec3, s: prim.Sphere) f32 {
    assert(std.math.approxEqRel(f32, mag(d), 1.0, 16.0 * math.eps));
    const ptoc: Vec3 = s.c - p;
    const coss: f32 = @sqrt(@max(1.0 - ((s.r * s.r) / dot(ptoc, ptoc)), 0.0));
    const cosd: f32 = dot(normalize(ptoc), d);
    return if (cosd >= (0.99 * coss)) math.sdiv(1.0, (2.0 * std.math.pi * (1.0 - coss))) else 0.0;
}

test "sampleSphereLight --- unit direction, bounded, no polar bias" {
    var rng = rand.PCGHash{ .state = @as(u32, @intCast(42)) };

    const p = Vec3{ 0.1, 0.2, 0.3 };
    const s = prim.Sphere{ .c = .{ 2.0, 2.2, 0.3 }, .r = 1.2 };

    const ptoc = sub(s.c, p);
    const cntr = normalize(ptoc);
    const sint_max = s.r / mag(ptoc);
    const cost_max = @sqrt(1.0 - sint_max * sint_max);
    const cost_cut = (1.0 + cost_max) / 2.0;

    var nlo: usize = 0;
    var nhi: usize = 0;
    for (1..(1 << 10)) |_| {
        const samp: Sample = sampleSphereLight(p, s, &rng);
        try std.testing.expectApproxEqRel(1.0, mag(samp.dir), 4.0 * math.eps);
        const cost: f32 = dot(cntr, samp.dir);
        try std.testing.expect(cost > cost_max);
        if (cost < cost_cut) {
            nlo += 1;
        } else {
            nhi += 1;
        }
    }
    const hifrac = @as(f32, @floatFromInt(nhi)) / @as(f32, @floatFromInt(nlo + nhi));
    try std.testing.expectApproxEqRel(0.5, hifrac, 0.04);
}

/// Samples the set of light sources in the scene.
/// This function constructs a continuous probability distribution from a discrete distribution over
/// the light sources (evenly weighted at the moment) and a continuous probability distribution over
/// each light source. Notice that discrete and continuous distributions compose nicely since each
/// discrete probability must be less than 1 and the collection sums to one. This turns into a
/// weighted average of continuous distributions (which each integrate to one).
pub fn sampleLights(
    p: Vec3,
    scene: geom.Scene,
    rng: *rand.PCGHash,
) Sample {
    const light: geom.Object = scene.objects[@mod(rng.uint32(), @as(u32, @intCast(scene.num_lights)))];
    const mPosition = math.transformPos(p, light.itfm);

    const one_light_sample: Sample = switch (light.geom) {
        .sphere => |sphere| sampleSphereLight(mPosition, sphere, rng),
        .mesh => unreachable,
        .box => unreachable,
    };

    const all_light_sample = Sample{
        .dir = math.transformDir(one_light_sample.dir, light.trfm),
        .p = one_light_sample.p / @as(f32, @floatFromInt(scene.num_lights)),
    };
    assert(std.math.approxEqAbs(f32, math.mag(all_light_sample.dir), 1.0, 4.0 * math.eps));

    return all_light_sample;
}

/// For the sampling process of multiple sphere lights above, computes the probability density of
/// the given sample direction.
///   This implementation sums probability densities over all light sources, I believe this should
///   handle the case of multiple overlapping lights correctly.
pub fn probLights(d: Vec3, p: Vec3, scene: geom.Scene) f32 {
    assert(std.math.approxEqRel(f32, mag(d), 1.0, 16.0 * math.eps));
    var sum: f32 = 0.0;
    for (scene.objects[0..scene.num_lights]) |light| {
        const md = math.transformDir(d, light.itfm);
        const mp = math.transformPos(p, light.itfm);
        sum += probSphereLight(md, mp, light.geom.sphere);
    }
    return sum / @as(f32, @floatFromInt(scene.num_lights));
}

inline fn sampleDisc(rng: *rand.PCGHash) struct { f32, f32 } {
    const r: f32 = @sqrt(rng.float32());
    const t: f32 = 2.0 * std.math.pi * rng.float32();
    const x: f32 = r * @cos(t);
    const y: f32 = r * @sin(t);
    return .{ x, y };
}

/// Cosine-weighted hemisphere sampling using Malley's method... sortof.
/// Really this function samples the light transport equation integrand assuming a Lambertian BRDF
/// and constant incoming radiance.
/// NOTE: The input normal vector MUST be normalized for correct results.
pub fn sampleLambertianBRDF(n: Vec3, rng: *rand.PCGHash) Sample {
    assert(std.math.approxEqRel(f32, mag(n), 1.0, 4.0 * math.eps));
    const x, const y = sampleDisc(rng);
    const z: f32 = @sqrt(@max(1.0 - x * x - y * y, 0.0));
    const x_axis, const y_axis, const z_axis = buildCoordinateAxes(n);
    const d = normalize(add(add(mul(x_axis, x), mul(y_axis, y)), mul(z_axis, z)));
    return .{ .dir = d, .p = dot(d, n) / std.math.pi };
}

/// Computes the probability density of a given direction under cosine-weighted hemisphere sampling.
pub fn probLambertianBRDF(d: Vec3, n: Vec3) f32 {
    assert(std.math.approxEqRel(f32, mag(d), 1.0, 4.0 * math.eps));
    assert(std.math.approxEqRel(f32, mag(n), 1.0, 4.0 * math.eps));
    return @max(dot(d, n) / std.math.pi, 0.0);
}

test "sampleLambertianBRDF --- is cosine weighted" {
    var rng = rand.PCGHash{ .state = @as(u32, @intCast(42)) };
    var nlo: usize = 0;
    var nhi: usize = 0;
    for (1..(1 << 10)) |_| {
        const dir: Vec3 = sampleLambertianBRDF(.{ 0.0, 0.0, 1.0 }, &rng).dir;
        if (dir[2] > comptime @sqrt(0.5)) nhi += 1 else nlo += 1;
    }
    const hifrac = @as(f32, @floatFromInt(nhi)) / @as(f32, @floatFromInt(nlo + nhi));
    try std.testing.expectApproxEqRel(0.5, hifrac, 0.01);
}

/// Computes specular reflection given a normal vector, and a vector "w" pointing toward the light
/// source (this is the opposite of the light's travel direction).
pub fn sampleSpecularBRDF(n: Vec3, w: Vec3) Sample {
    return .{ .dir = prim.reflect(w, n), .p = 1.0 };
}

/// Computes the probability density of a given direction under a Dirac sampling... sortof.
///   Really specular reflection is a Dirac function so the probability density should be infinite.
///   This only works when input to a standard Monte Carlo estimator and the function being sampled
///   is also Dirac (Dirac delas in numerator and denominator cancel).
pub fn probSpecularBRDF(d: Vec3, n: Vec3, w: Vec3) f32 {
    assert(std.math.approxEqRel(f32, mag(d), 1.0, 4.0 * math.eps));
    assert(std.math.approxEqRel(f32, mag(n), 1.0, 4.0 * math.eps));
    assert(std.math.approxEqRel(f32, mag(w), 1.0, 4.0 * math.eps));
    const specular: Vec3 = prim.reflect(w, n);
    return if (@abs(1.0 - dot(specular, d)) < 16.0 * math.eps) 1.0 else 0.0;
}

test "sampleSpecularBRDF --- correct direction" {
    const n: Vec3 = normalize(.{ -1.0, 0.0, -1.0 });
    const w: Vec3 = normalize(.{ 0.0, 0.0, -1.0 });
    const r: Vec3 = sampleSpecularBRDF(n, w).dir;
    try std.testing.expectApproxEqRel(-1.0, r[0], 4.0 * math.eps);
    try std.testing.expectApproxEqAbs(0.0, r[1], 4.0 * math.eps);
    try std.testing.expectApproxEqAbs(0.0, r[2], 4.0 * math.eps);
}

test "sampleSpecularBRDF --- equal dot product" {
    const n: Vec3 = normalize(.{ -1.0, -1.0, -1.0 });
    const w: Vec3 = normalize(.{ 3.0, 2.0, 1.0 });
    const r: Vec3 = sampleSpecularBRDF(n, w).dir;
    try std.testing.expectApproxEqRel(dot(n, w), dot(n, r), 4.0 * math.eps);
}

/// Isotropic Trowbridge-Reitz microfacet normal distribution function.
pub fn D(wm: Vec3, a: f32) f32 {
    const costh: f32 = wm[2];
    const cos2t: f32 = costh * costh;
    const cos4t: f32 = cos2t * cos2t;
    const sin2t: f32 = 1.0 - cos2t;
    const tan2t: f32 = sin2t / cos2t;
    const inva2: f32 = 1.0 / (a * a);
    const inpar: f32 = 1.0 + tan2t * (cos2t * inva2 + sin2t * inva2);
    return 1.0 / (std.math.pi * a * a * cos4t * inpar * inpar);
}

fn L(w: Vec3, a: f32) f32 {
    const costh: f32 = w[2];
    const cos2t: f32 = costh * costh;
    const sin2t: f32 = 1.0 - cos2t;
    const tan2t: f32 = sin2t / cos2t;
    return 0.5 * (@sqrt(1.0 + a * a * tan2t) - 1.0);
}

/// Isotropic Trowbridge-Reitz masking function.
fn G1(w: Vec3, a: f32) f32 {
    return 1.0 / (1.0 + L(w, a));
}

/// Isotropic Trowbridge-Reitz masking/shadowing function.
pub fn G(wi: Vec3, wo: Vec3, a: f32) f32 {
    return 1.0 / (1.0 + L(wi, a) + L(wo, a));
}

/// Rough surface visible normal distribution described in Physically Based Rendering 4th ed.
/// section 9.6.4.
fn visibleNormalDistribution(w: Vec3, wm: Vec3, a: f32) f32 {
    const costh = w[2];
    return (G1(w, a) / costh) * D(wm, a) * @max(0.0, dot(w, wm));
}

/// Rough surface visible normal sampling technique described in Physically Based Rendering 4th ed.
/// section 9.6.4. The calculation is performed in a local reflection coordinate system.
fn sampleVisibleNormalDistribution(lw: Vec3, a: f32, rng: *rand.PCGHash) Vec3 {
    const hw: Vec3 = normalize(Vec3{ a * lw[0], a * lw[1], lw[2] });
    const t0: Vec3 = if (hw[2] < (1.0 - 100.0 * math.eps)) normalize(cross(math.unit_z, hw)) else math.unit_x;
    const t1: Vec3 = cross(hw, t0);
    const tx, const ty = sample_truncated_hemisphere: {
        const sx, var sy = sampleDisc(rng);
        const hh = @sqrt(@max(1.0 - sx * sx, 0.0));
        const ct = hw[2];
        sy *= 0.5 * (1.0 + ct);
        sy += 0.5 * hh * (1.0 - ct);
        break :sample_truncated_hemisphere .{ sx, sy };
    };
    const tz: f32 = @sqrt(@max(1.0 - tx * tx - ty * ty, 0.0));
    const hs: Vec3 = mul(t0, tx) + mul(t1, ty) + mul(hw, tz);
    return normalize(Vec3{ a * hs[0], a * hs[1], hs[2] });
}

test "sampleVisibleNormalDistribution --- produces plausible samples" {
    var rng = rand.PCGHash{ .state = @as(u32, @intCast(42)) };

    const w = normalize(Vec3{ 1.0, 1.0, 1.0 });
    const alphas = [_]f32{ 1.0, 0.5, 0.1 };

    for (alphas) |a| {
        for (0..(1 << 10)) |_| {
            const sample: Vec3 = sampleVisibleNormalDistribution(w, a, &rng);
            try std.testing.expect(sample[2] > 0.0);
            try std.testing.expect(dot(w, sample) > 0.0);
        }
    }

    const sample: Vec3 = sampleVisibleNormalDistribution(w, 0.001, &rng);
    try std.testing.expect(sample[2] > 0.99999);
}

/// Torrance-Sparrow BRDF for the Trowbridge-Reitz microfacet normal distribution. This function and
/// its sub-functions follow the procedure outlined in PBR 4ed section 9.6. Multiple-scattering is
/// ignored. The input vieweing direction "gw" points from the surface toward the viewer.
pub fn sampleTorranceSparrowBRDF(gn: Vec3, gw: Vec3, a: f32, rng: *rand.PCGHash) ?Sample {
    assert(std.math.approxEqRel(f32, mag(gn), 1.0, 16.0 * math.eps));
    // std.debug.print("{}\n", .{mag(gw)});
    assert(std.math.approxEqRel(f32, mag(gw), 1.0, 16.0 * math.eps));
    const l0, const l1, const l2 = buildCoordinateAxes(gn);
    const lw: Vec3 = .{ dot(gw, l0), dot(gw, l1), dot(gw, l2) };
    const ls: Vec3 = sampleVisibleNormalDistribution(lw, a, rng);
    const lr: Vec3 = prim.reflect(lw, ls);
    if (lr[2] <= 0.0) return null;
    return .{
        .dir = mul(l0, lr[0]) + mul(l1, lr[1]) + mul(l2, lr[2]),
        .p = visibleNormalDistribution(lw, ls, a) / (4.0 * dot(ls, lw)),
    };
}

pub fn probTorranceSparrowBRDF(gd: Vec3, gn: Vec3, gw: Vec3, a: f32) f32 {
    // std.debug.print("{}\n", .{mag(gd)});
    assert(std.math.approxEqRel(f32, mag(gd), 1.0, 16.0 * math.eps));
    assert(std.math.approxEqRel(f32, mag(gn), 1.0, 16.0 * math.eps));
    assert(std.math.approxEqRel(f32, mag(gw), 1.0, 16.0 * math.eps));
    const l0, const l1, const l2 = buildCoordinateAxes(gn);
    const ld: Vec3 = .{ dot(gd, l0), dot(gd, l1), dot(gd, l2) };
    const lw: Vec3 = .{ dot(gw, l0), dot(gw, l1), dot(gw, l2) };
    const lm: Vec3 = div(ld + lw, math.mag(ld + lw));
    return math.sdiv(visibleNormalDistribution(lw, lm, a), (4.0 * dot(lm, lw)));
}
