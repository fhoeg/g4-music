# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
# Renders the G4 Chat app icon: a large blue "veil" marble with smaller ones in orbit.
#   blender -b --factory-startup -P chat_icon.py -- OUT.png [SIZE] [SAMPLES]
import bpy, sys, math, os, runpy
from mathutils import Vector, Matrix

HERE = os.path.dirname(os.path.abspath(__file__))
STYLE = runpy.run_path(os.path.join(HERE, "ominous", "marble_ominous.py"), run_name="palette")["STYLE"]

CAM = Vector((0, -11, 0))
TILT = (math.radians(40), math.radians(-22))      # orbit: lean towards the viewer, roll
ORBIT = 1.46
# colour, angle on the orbit (270 = nearest the viewer), radius, noise seed, light position
MOONS = (
    ("amber",  238, .46, 2.0, (-.10, .25)),
    ("green",  314, .36, 9.0, (.10, .25)),
    ("violet",  12, .35, 5.0, (-.20, .20)),
    ("red",     76, .37, 3.0, (-.10, .30)),
    ("teal",   172, .35, 7.0, (.05, .25)),
)
RING = True


def render(out, size=1024, samples=256, ring=RING, moons=MOONS, hero_seed=0.0, hero_light=(-.10, .30), hero_gain=1.0, lens=103, shift=(-.006, -.052)):
    for coll in (bpy.data.objects, bpy.data.meshes, bpy.data.materials, bpy.data.lights,
                 bpy.data.cameras, bpy.data.worlds, bpy.data.curves):
        for item in list(coll):
            coll.remove(item)
    sc = bpy.context.scene

    def own(o, parent):
        o.parent = parent
        return o

    glass = bpy.data.materials.new("glass"); glass.use_nodes = True
    b = glass.node_tree.nodes["Principled BSDF"]
    for k, v in (("Base Color", (.97, .98, 1, 1)), ("Transmission Weight", 1.0), ("Roughness", .004), ("IOR", 1.48)):
        b.inputs[k].default_value = v

    def sphere(name, rad, mat, parent):
        bpy.ops.mesh.primitive_uv_sphere_add(segments=192, ring_count=96, radius=rad)
        o = bpy.context.object; o.name = name
        bpy.ops.object.shade_smooth()
        o.data.materials.append(mat)
        return own(o, parent)

    def marble(name, centre, radius, seed, lit, gain=1.0):
        """A veil marble in its own space, turned towards the camera."""
        dark, deep, mid, light, accent = STYLE[name]
        full = [(0.0, dark), (.25, deep), (.62, mid), (1.0, light)]
        root = bpy.data.objects.new(name, None); sc.collection.objects.link(root)
        y = (Vector(centre) - CAM).normalized(); x = y.cross(Vector((0, 0, 1))).normalized(); z = x.cross(y)
        root.matrix_world = Matrix.Translation(centre) @ Matrix((x, y, z)).transposed().to_4x4() @ Matrix.Scale(radius, 4)

        def material(title):
            m = bpy.data.materials.new(name + " " + title); m.use_nodes = True
            nt = m.node_tree; nt.nodes.clear()
            def new(kind, **kw):
                n = nt.nodes.new(kind)
                for k, v in kw.items(): setattr(n, k, v)
                return n
            def put(v, s):
                if isinstance(v, bpy.types.NodeSocket): nt.links.new(v, s)
                else: s.default_value = v
            def op(o, *a):
                n = new("ShaderNodeMath", operation=o)
                for i, v in enumerate(a): put(v, n.inputs[i])
                return n.outputs[0]
            def ramp(v):
                n = new("ShaderNodeValToRGB"); n.color_ramp.interpolation = "EASE"; e = n.color_ramp.elements
                while len(e) < len(full): e.new(.5)
                for el, (p, c) in zip(e, full): el.position = p; el.color = (*c, 1)
                put(v, n.inputs[0]); return n.outputs[0]
            def emit(c, s=1.0):
                n = new("ShaderNodeEmission"); put((*c, 1) if isinstance(c, tuple) else c, n.inputs[0]); put(s, n.inputs[1])
                return n.outputs[0]
            pos = new("ShaderNodeTexCoord", object=root).outputs["Object"]
            def glow(p, reach):
                d = new("ShaderNodeVectorMath", operation="DISTANCE"); put(pos, d.inputs[0]); d.inputs[1].default_value = p
                return op("EXPONENT", op("MULTIPLY", op("POWER", op("DIVIDE", d.outputs["Value"], reach), 1.5), -1.0))
            def add(p, q):
                n = new("ShaderNodeAddShader"); put(p, n.inputs[0]); put(q, n.inputs[1]); return n.outputs[0]
            def finish(sh, alpha=None):
                if alpha is not None:
                    mix = new("ShaderNodeMixShader"); put(alpha, mix.inputs[0])
                    put(new("ShaderNodeBsdfTransparent").outputs[0], mix.inputs[1]); put(sh, mix.inputs[2]); sh = mix.outputs[0]
                put(sh, new("ShaderNodeOutputMaterial").inputs[0]); return m
            return new, put, op, ramp, emit, pos, glow, add, finish

        lx, lz = lit
        new, put, op, ramp, emit, pos, glow, add, finish = material("wall")
        sh = add(emit(ramp(op("MULTIPLY", glow((.5*lx, .82, .5*lz), .28), .80*gain))),
                 emit(accent, op("MULTIPLY", glow((-.3*lx, .82, -.42), .26), .22)))
        sphere(name + " wall", .95, finish(sh, new("ShaderNodeNewGeometry").outputs["Backfacing"]), root)

        for i, (dy, level, tilt, reach) in enumerate(((.42, .26, .95, .36), (.16, .02, -.80, .32), (-.10, -.22, .60, .28), (-.34, -.46, -.35, .24))):
            new, put, op, ramp, emit, pos, glow, add, finish = material("fold %d" % i)
            shift = new("ShaderNodeVectorMath", operation="ADD"); put(pos, shift.inputs[0])
            shift.inputs[1].default_value = (seed*5.3 + i*3.1, 0, 0)
            noise = new("ShaderNodeTexNoise"); noise.inputs["Scale"].default_value = 1.05; noise.inputs["Detail"].default_value = 0
            put(shift.outputs[0], noise.inputs["Vector"])
            sep = new("ShaderNodeSeparateXYZ"); put(pos, sep.inputs[0])
            crest = op("ADD", op("ADD", op("MULTIPLY", op("SUBTRACT", noise.outputs["Fac"], .5), 1.5),
                                 op("MULTIPLY", sep.outputs[0], tilt)), level)
            depth = op("SUBTRACT", crest, sep.outputs[2])
            fade = op("EXPONENT", op("DIVIDE", op("MULTIPLY", op("MAXIMUM", depth, 0.0), -1.0), reach))
            val = op("MULTIPLY", fade, op("ADD", .07, op("MULTIPLY", glow((lx, .30, lz), .62), 1.15*gain)))
            mr = new("ShaderNodeMapRange", interpolation_type="SMOOTHSTEP"); put(depth, mr.inputs["Value"])
            mr.inputs["From Min"].default_value = -.05; mr.inputs["From Max"].default_value = .09
            bpy.ops.mesh.primitive_circle_add(vertices=192, radius=math.sqrt(.94**2 - dy*dy), fill_type="NGON",
                                              location=(0, dy, 0), rotation=(math.pi/2, 0, 0))
            o = own(bpy.context.object, root); o.name = "%s fold %d" % (name, i)
            o.data.materials.append(finish(emit(ramp(val)), mr.outputs[0]))
        sphere(name + " glass", 1.0, glass, root)

    marble("blue", (0, 0, 0), 1.0, hero_seed, hero_light, hero_gain)

    frame = Matrix.Rotation(TILT[1], 4, "Y") @ Matrix.Rotation(TILT[0], 4, "X")
    for name, deg, rad, seed, lit in moons:
        a = math.radians(deg)
        marble(name, frame @ Vector((ORBIT*math.cos(a), ORBIT*math.sin(a), 0)), rad, seed, lit, 1.15)

    if ring:
        chrome = bpy.data.materials.new("chrome"); chrome.use_nodes = True
        p = chrome.node_tree.nodes["Principled BSDF"]
        p.inputs["Base Color"].default_value = (.80, .83, .88, 1); p.inputs["Metallic"].default_value = 1; p.inputs["Roughness"].default_value = .12
        # open arcs: the ring stops at each marble instead of running through its glass
        spans = []
        ordered = sorted((deg, 2*math.degrees(math.asin(rad*1.0/(2*ORBIT)))) for _, deg, rad, _, _ in moons)
        for (d0, h0), (d1, h1) in zip(ordered, ordered[1:] + [(ordered[0][0]+360, ordered[0][1])]):
            spans.append((d0+h0-.5, d1-h1+.5))
        cu = bpy.data.curves.new("orbit", "CURVE"); cu.dimensions = "3D"; cu.bevel_depth = .027; cu.bevel_resolution = 8
        for lo, hi in spans:
            n = max(8, int(hi-lo)*2); s = cu.splines.new("POLY"); s.points.add(n-1)
            for i in range(n):
                a = math.radians(lo + (hi-lo)*i/(n-1)); s.points[i].co = (ORBIT*math.cos(a), ORBIT*math.sin(a), 0, 1)
            s.use_smooth = True
        o = bpy.data.objects.new("orbit", cu); sc.collection.objects.link(o); o.matrix_world = frame; cu.materials.append(chrome)

    w = bpy.data.worlds.new("room"); sc.world = w; w.use_nodes = True
    nt = w.node_tree; nt.nodes.clear()
    tc = nt.nodes.new("ShaderNodeTexCoord"); sp = nt.nodes.new("ShaderNodeSeparateXYZ")
    mr = nt.nodes.new("ShaderNodeMapRange"); mr.inputs["From Min"].default_value = -1
    rp = nt.nodes.new("ShaderNodeValToRGB"); e = rp.color_ramp.elements
    e[0].position = .30; e[0].color = (.02, .022, .028, 1); e[1].position = .62; e[1].color = (.06, .07, .09, 1)
    q = e.new(1.0); q.color = (.35, .40, .50, 1)
    bg = nt.nodes.new("ShaderNodeBackground"); ow = nt.nodes.new("ShaderNodeOutputWorld")
    for a, c in ((tc.outputs["Generated"], sp.inputs[0]), (sp.outputs[2], mr.inputs["Value"]), (mr.outputs[0], rp.inputs[0]),
                 (rp.outputs[0], bg.inputs[0]), (bg.outputs[0], ow.inputs[0])):
        nt.links.new(a, c)

    # the side strips light only the small marbles and the ring: on the blue one their
    # reflections would be cut into shards by the marbles in front of it
    small = bpy.data.collections.get("small marbles") or bpy.data.collections.new("small marbles")
    for o in bpy.data.objects:
        if o.type in ("MESH", "CURVE") and not o.name.startswith("blue "):
            small.objects.link(o)

    def softbox(loc, energy, sx, sy, col=(1, 1, 1), only=None):
        l = bpy.data.lights.new("softbox", "AREA"); l.shape = "RECTANGLE"; l.size = sx; l.size_y = sy; l.energy = energy; l.color = col
        o = bpy.data.objects.new("softbox", l); sc.collection.objects.link(o)
        if only:
            o.light_linking.receiver_collection = only
        o.location = loc; o.rotation_euler = (-Vector(loc)).to_track_quat("-Z", "Y").to_euler()
    softbox((-3.6, -5.0, 5.2), 900, 3.4, 2.2)                     # window, upper left
    softbox((6.0, -2.5, -1.5), 260, .9, 4.0, (.80, .88, 1), small)       # strip, right
    softbox((-5.5, 2.5, -2.5), 260, .8, 4.5, (.85, .92, 1), small)       # rim, left
    softbox((0, 4.0, 6.5), 500, 5.0, 1.2)                         # rim, top

    cam = bpy.data.cameras.new("cam"); cam.lens = lens; cam.shift_x, cam.shift_y = shift; cam.sensor_width = 36
    co = bpy.data.objects.new("cam", cam); sc.collection.objects.link(co); sc.camera = co
    co.location = CAM; co.rotation_euler = (math.pi/2, 0, 0)

    sc.render.engine = "CYCLES"
    try:
        pr = bpy.context.preferences.addons["cycles"].preferences
        pr.compute_device_type = "METAL"; pr.get_devices()
        for d in pr.devices: d.use = True
        sc.cycles.device = "GPU"
    except Exception as ex:
        print("gpu:", ex)
    sc.cycles.samples = samples; sc.cycles.use_denoising = True
    sc.cycles.transparent_max_bounces = 48; sc.cycles.max_bounces = 20; sc.cycles.transmission_bounces = 20
    sc.render.film_transparent = True
    sc.render.resolution_x = sc.render.resolution_y = size; sc.render.resolution_percentage = 100
    sc.view_settings.view_transform = "Standard"
    s = sc.render.image_settings; s.file_format = "PNG"; s.color_mode = "RGBA"; s.color_depth = "8"
    sc.render.filepath = out
    bpy.ops.render.render(write_still=True)


if __name__ == "__main__" and "--" in sys.argv:
    a = sys.argv[sys.argv.index("--")+1:]
    render(os.path.abspath(a[0]), *(int(v) for v in a[1:3]))
