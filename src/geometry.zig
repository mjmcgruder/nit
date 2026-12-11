const std = @import("std");

const math = @import("math.zig");
const mesh = @import("geometry_mesh.zig");
const prim = @import("geometry_primitives.zig");

test {
    _ = mesh;
    _ = prim;
}

pub const GeometryType = union(enum) {
    sphere: prim.Sphere,
    box: prim.Box,
    mesh: mesh.Mesh,
};

pub const Material = enum { diffuse, specular, rough };

pub const Object = struct {
    geom: GeometryType = undefined,
    trfm: math.Mat4 = math.makeIdentityTransform(),
    itfm: math.Mat4 = math.makeIdentityTransform(),
    refl: math.Vec3 = .{ 1.0, 1.0, 1.0 },
    emit: math.Vec3 = .{ 0.0, 0.0, 0.0 },
    mtrl: Material = Material.diffuse,
    alph: f32 = 0.5,
};

pub const Scene = struct {
    objects: []const Object = undefined,
    num_lights: usize = 0,
};

pub const IntersectResult = struct {
    geom: prim.IntersectResult = .{},
    refl: math.Vec3 = .{ 0.0, 0.0, 0.0 },
    emit: math.Vec3 = .{ 0.0, 0.0, 0.0 },
    mtrl: Material = Material.diffuse,
    alph: f32 = 0.5, // TODO: Object and IntersectResult surface information is common, abstract
};

fn intersectRayObject(wray: prim.Ray, obj: Object) ?IntersectResult {
    const mray: prim.Ray = .{
        .o = math.transformPos(wray.o, obj.itfm),
        .d = math.transformDir(wray.d, obj.itfm),
    };

    var intersect_geom: ?prim.IntersectResult = switch (obj.geom) {
        .sphere => |geom_sphere| prim.intersectRaySphere(mray, geom_sphere.r),
        .box => |geom_box| prim.intersectRayBox(mray, geom_box.size()),
        .mesh => |geom_mesh| mesh.intersectRayMesh(mray, geom_mesh),
    };

    if (intersect_geom) |*geom_result| {
        geom_result.norm = math.normalize( // <- necessary b/c transform could scale normal
            math.transformDir(geom_result.norm, obj.trfm),
        );
        return IntersectResult{
            .geom = geom_result.*,
            .refl = obj.refl,
            .emit = obj.emit,
            .mtrl = obj.mtrl,
            .alph = obj.alph,
        };
    } else {
        return null;
    }
}

pub fn intersectScene(ray: prim.Ray, scene: Scene) ?IntersectResult {
    const far = comptime std.math.floatMax(f32);

    var intersect = IntersectResult{ .geom = .{ .t = far } };
    for (scene.objects) |object| {
        if (intersectRayObject(ray, object)) |result| {
            if (result.geom.t < intersect.geom.t) {
                intersect = result;
            }
        }
    }

    return if (intersect.geom.t == far) null else intersect;
}
