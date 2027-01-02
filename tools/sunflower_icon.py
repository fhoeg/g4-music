# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
# Renders the glossy Sunflower icon, drawn to stay readable at 48x48:
#   blender -b --factory-startup -P sunflower_icon.py -- OUT.png [SIZE] [SAMPLES]
# Works in its own scene ("Sunflower") and leaves other scenes of an open file alone.
import bpy, sys, math, os
from mathutils import Vector, Matrix

PETALS = 13             # per ring; more turns to mush at 48 px
LEAVES = True
TILT = (math.radians(-16), math.radians(14))    # look up a little, turn to the side


def render(out, size=512, samples=256, petals=PETALS, leaves=LEAVES, lens=119, shift=(-.037, -.040)):
    old = bpy.data.scenes.get("Sunflower")
    if old:
        for o in list(old.objects):
            data = o.data
            bpy.data.objects.remove(o)
            if data is not None and data.users == 0:
                bpy.data.batch_remove([data])
        sc = old
    else:
        sc = bpy.data.scenes.new("Sunflower")

    def link(name, data, matrix=None):
        o = bpy.data.objects.new(name, data); sc.collection.objects.link(o)
        if matrix is not None:
            o.matrix_world = matrix
        return o

    def gloss(name, stops, rough=.22, emit=0.0, coat=1.0):
        """Lacquered material; stops run along the UV's u (root to tip)."""
        m = bpy.data.materials.new(name); m.use_nodes = True; nt = m.node_tree
        p = nt.nodes["Principled BSDF"]
        ramp = nt.nodes.new("ShaderNodeValToRGB"); e = ramp.color_ramp.elements
        while len(e) < len(stops): e.new(.5)
        for el, (x, c) in zip(e, stops): el.position = x; el.color = (*c, 1)
        uv = nt.nodes.new("ShaderNodeUVMap"); uv.uv_map = "uv"; sep = nt.nodes.new("ShaderNodeSeparateXYZ")
        nt.links.new(uv.outputs[0], sep.inputs[0]); nt.links.new(sep.outputs[0], ramp.inputs[0])
        nt.links.new(ramp.outputs[0], p.inputs["Base Color"])
        nt.links.new(ramp.outputs[0], p.inputs["Emission Color"])
        for k, v in (("Roughness", rough), ("Coat Weight", coat), ("Coat Roughness", .03), ("Coat IOR", 1.6),
                     ("Emission Strength", emit)):
            p.inputs[k].default_value = v
        return m

    def blade(name, length, width, puff, curl, lift, mat, groove=.0, point=1.0):
        """Plump petal or leaf along +Y, facing +Z. Closed pillow shape, so it catches round highlights."""
        nu, nv = 40, 24
        verts, uvs, faces = [], [], []
        for i in range(nu+1):
            u = i/nu
            w = width*(math.sin(math.pi*(.07+.93*u)**.82)**(.62 if u < .5 else .62+.55*point*(u-.5)*2)) if u < 1 else 0
            y = length*u
            z0 = lift*math.sin(math.pi*u*.9) - curl*u*u
            for j in range(nv):
                a = 2*math.pi*j/nv
                v, h = math.cos(a), math.sin(a)
                thick = puff*min(1, (w/width)**.8 if w > 0 else 0)
                z = z0 + h*thick*(1.0 if h > 0 else .35)
                if h > 0 and groove: z -= groove*thick*math.exp(-(v/.20)**2)*math.sin(math.pi*min(1, u*1.1))
                verts.append((w*v, y, z)); uvs.append((u, j/nv))
        for i in range(nu):
            for j in range(nv):
                k = (j+1) % nv
                faces.append((i*nv+j, i*nv+k, (i+1)*nv+k, (i+1)*nv+j))
        me = bpy.data.meshes.new(name); me.from_pydata(verts, [], faces); me.update()
        layer = me.uv_layers.new(name="uv")
        for l in me.loops: layer.data[l.index].uv = uvs[l.vertex_index]
        me.polygons.foreach_set("use_smooth", [True]*len(me.polygons))
        me.materials.append(mat)
        return me

    # flower space: +Z is the face of the flower
    root = Matrix.Rotation(TILT[1], 4, "Z") @ Matrix.Rotation(math.pi/2 + TILT[0], 4, "X")

    yellow = gloss("petal front", [(0, (.62, .07, .0)), (.38, (1.0, .36, .0)), (.75, (1.0, .60, .005)), (1, (1.0, .74, .03))], rough=.35, emit=.08)
    orange = gloss("petal back", [(0, (.45, .05, .0)), (.55, (.86, .22, .0)), (1, (1.0, .44, .0))], emit=.05)
    green = gloss("leaf", [(0, (.01, .10, .01)), (.5, (.03, .30, .02)), (1, (.16, .58, .05))], emit=.04)

    step = 2*math.pi/petals
    front = blade("petal front", 1.06, .262, .105, .10, .16, yellow, groove=.45)
    back = blade("petal back", 1.16, .27, .09, .22, .08, orange, groove=.35)
    for i in range(petals):
        wob = math.sin(i*2.4)       # small irregularity, repeatable
        for me, off, r0, z, s in ((back, .5, .44, -.16, 1+.03*wob), (front, 0, .46, 0.0, 1+.035*math.sin(i*1.7+1))):
            a = (i+off)*step + .03*wob
            link(me.name, me, root @ Matrix.Rotation(a, 4, "Z") @ Matrix.Translation((0, r0, z))
                 @ Matrix.Rotation(.10*wob, 4, "Y") @ Matrix.Diagonal((1, s, 1, 1)))

    if leaves:
        leaf = blade("leaf", 1.02, .40, .07, .18, .12, green, groove=.8, point=1.5)
        for deg in (128, -128):
            link("leaf", leaf, root @ Matrix.Rotation(math.radians(deg), 4, "Z") @ Matrix.Translation((0, .90, -.52)))

    # heart: a dark cushion with lacquered seeds in the sunflower's own spiral order
    def ball(name, mat, seg=64):
        me = bpy.data.meshes.new(name); import bmesh
        bm = bmesh.new(); bmesh.ops.create_uvsphere(bm, u_segments=seg, v_segments=seg//2, radius=1); bm.to_mesh(me); bm.free()
        uv = me.uv_layers.new(name="uv").data
        uv.foreach_set("uv", [0.0]*(2*len(uv)))       # one colour: the first stop
        me.polygons.foreach_set("use_smooth", [True]*len(me.polygons)); me.materials.append(mat)
        return me
    cushion = gloss("cushion", [(0, (.022, .005, .001))], rough=.8, coat=0.0)
    cushion.node_tree.nodes["Principled BSDF"].inputs["Specular IOR Level"].default_value = .1
    dark = gloss("seed dark", [(0, (.070, .018, .004))], rough=.18)
    warm = gloss("seed warm", [(0, (.34, .085, .006))], rough=.18)
    R, H = .62, .26
    link("cushion", ball("cushion", cushion, 96), root @ Matrix.Translation((0, 0, .02)) @ Matrix.Diagonal((R, R, H, 1)))
    md, mw = ball("seed dark", dark, 32), ball("seed warm", warm, 32)
    n = 76
    for i in range(n):
        t = math.sqrt((i+.5)/n); a = i*math.radians(137.508); r = t*R*.985
        z = .02 + H*math.sqrt(max(0, 1-(r/R)**2))
        nrm = Vector((r*math.cos(a)/R**2, r*math.sin(a)/R**2, (z-.02)/H**2)).normalized()
        s = .046 + .022*t
        link("seed", mw if t > .74 else md, root @ Matrix.Translation((r*math.cos(a), r*math.sin(a), z))
             @ nrm.to_track_quat("Z", "Y").to_matrix().to_4x4() @ Matrix.Diagonal((s, s, s*.9, 1)))

    w = bpy.data.worlds.get("sunflower room") or bpy.data.worlds.new("sunflower room")
    sc.world = w; w.use_nodes = True
    w.node_tree.nodes["Background"].inputs[0].default_value = (.62, .72, .90, 1)
    w.node_tree.nodes["Background"].inputs[1].default_value = .22

    def softbox(loc, energy, sx, sy, col=(1, 1, 1)):
        l = bpy.data.lights.new("softbox", "AREA"); l.shape = "RECTANGLE"; l.size = sx; l.size_y = sy; l.energy = energy; l.color = col
        link("softbox", l, Matrix.Translation(loc) @ (-Vector(loc)).to_track_quat("-Z", "Y").to_matrix().to_4x4())
    softbox((-3.2, -4.6, 5.0), 620, 3.4, 2.4)
    softbox((5.0, -3.0, .5), 90, 1.0, 4.0, (1, .93, .80))
    softbox((0, 3.0, 5.0), 160, 4.0, 1.0)

    cam = bpy.data.cameras.new("sunflower cam"); cam.lens = lens; cam.sensor_width = 36; cam.shift_x, cam.shift_y = shift
    sc.camera = link("sunflower cam", cam, Matrix.Translation((0, -11, 0)) @ Matrix.Rotation(math.pi/2, 4, "X"))

    sc.render.engine = "CYCLES"
    try:
        pr = bpy.context.preferences.addons["cycles"].preferences
        pr.compute_device_type = "METAL"; pr.get_devices()
        for d in pr.devices: d.use = True
        sc.cycles.device = "GPU"
    except Exception as ex:
        print("gpu:", ex)
    sc.cycles.samples = samples; sc.cycles.use_denoising = True
    sc.render.film_transparent = True
    sc.render.resolution_x = sc.render.resolution_y = size; sc.render.resolution_percentage = 100
    sc.view_settings.view_transform = "Standard"
    s = sc.render.image_settings; s.file_format = "PNG"; s.color_mode = "RGBA"; s.color_depth = "8"
    sc.render.filepath = out
    bpy.ops.render.render(write_still=True, scene=sc.name)


if __name__ == "__main__" and "--" in sys.argv:
    a = sys.argv[sys.argv.index("--")+1:]
    render(os.path.abspath(a[0]), *(int(v) for v in a[1:3]))
