# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
# Renders the "ominous" G4 Chat marbles (moving light, dark shapes, no spirals):
#   blender -b --factory-startup -P marble_ominous.py -- COLOUR OUTDIR SIZE FRAMES SAMPLES VARIANT [STEP]
# Same arguments and frame names as ../marble.py, so ../strip.py packs the result.
# VARIANT 0 = eclipse, 1 = drift, 2 = veil. STEP renders every n-th frame (previews).
import bpy, sys, math
from mathutils import Vector

TAU = 2 * math.pi

# linear RGB: dark, deep, mid, light, accent (the accent tints rims and the far side)
STYLE = {
 "blue":   ((.000,.001,.008), (.002,.012,.20), (.008,.16,.90), (.45,.80,1.0), (.10,.02,.55)),
 "amber":  ((.006,.001,.000), (.16,.010,.000), (.95,.17,.002), (1.0,.72,.22), (.50,.004,.01)),
 "green":  ((.000,.004,.002), (.000,.060,.025), (.015,.50,.08), (.62,1.0,.35), (.00,.16,.20)),
 "red":    ((.005,.000,.001), (.13,.000,.006), (.85,.008,.012), (1.0,.38,.20), (.30,.00,.16)),
 "violet": ((.003,.000,.008), (.045,.003,.15), (.33,.035,.80), (.85,.58,1.0), (.45,.01,.25)),
 "teal":   ((.000,.004,.006), (.000,.045,.080), (.000,.42,.48), (.55,1.0,.92), (.01,.08,.40)),
 "gold":   ((.005,.003,.000), (.12,.045,.000), (.80,.44,.015), (1.0,.92,.50), (.35,.07,.00)),
 "silver": ((.002,.003,.004), (.035,.042,.055), (.34,.39,.48), (.94,.97,1.0), (.06,.09,.20)),
}


def render(name, out, size, frames, samples, variant=0, step=1):
    dark, deep, mid, light, accent = STYLE[name]
    hue = list(STYLE).index(name)
    start = TAU * ((hue * 3) % 8) / 8      # colours are out of phase with each other

    for coll in (bpy.data.objects, bpy.data.meshes, bpy.data.materials, bpy.data.lights,
                 bpy.data.cameras, bpy.data.worlds):
        for item in list(coll):
            coll.remove(item)
    sc = bpy.context.scene
    anim = []       # callables taking the loop angle 0..TAU

    class Nodes:
        """Small helper so that shader maths stays readable."""
        def __init__(self, title):
            self.mat = bpy.data.materials.new(title)
            self.mat.use_nodes = True
            self.nt = self.mat.node_tree
            self.nt.nodes.clear()

        def new(self, kind, **kw):
            n = self.nt.nodes.new(kind)
            for k, v in kw.items():
                setattr(n, k, v)
            return n

        def put(self, v, sock):
            if isinstance(v, bpy.types.NodeSocket):
                self.nt.links.new(v, sock)
            else:
                sock.default_value = v

        def m(self, op, *args):
            n = self.new("ShaderNodeMath", operation=op)
            for i, v in enumerate(args):
                self.put(v, n.inputs[i])
            return n.outputs[0]

        def v(self, op, *args):
            n = self.new("ShaderNodeVectorMath", operation=op)
            for i, a in enumerate(args):
                self.put(a, n.inputs[i])
            return n.outputs["Value" if op in ("DOT_PRODUCT", "LENGTH", "DISTANCE") else "Vector"]

        def smooth(self, x, lo, hi, a=0.0, b=1.0):
            n = self.new("ShaderNodeMapRange", interpolation_type="SMOOTHSTEP")
            for k, val in (("Value", x), ("From Min", lo), ("From Max", hi), ("To Min", a), ("To Max", b)):
                self.put(val, n.inputs[k])
            return n.outputs["Result"]

        def ramp(self, x, stops):
            n = self.new("ShaderNodeValToRGB")
            n.color_ramp.interpolation = "EASE"
            e = n.color_ramp.elements
            while len(e) < len(stops):
                e.new(0.5)
            for el, (p, c) in zip(e, stops):
                el.position = p
                el.color = (*c, 1)
            self.put(x, n.inputs[0])
            return n.outputs[0]

        def emit(self, col, strength=1.0):
            n = self.new("ShaderNodeEmission")
            self.put((*col, 1) if isinstance(col, tuple) else col, n.inputs["Color"])
            self.put(strength, n.inputs["Strength"])
            return n.outputs[0]

        def add(self, a, b):
            n = self.new("ShaderNodeAddShader")
            self.put(a, n.inputs[0]); self.put(b, n.inputs[1])
            return n.outputs[0]

        def finish(self, shader, alpha=None):
            if alpha is not None:
                mix = self.new("ShaderNodeMixShader")
                self.put(alpha, mix.inputs[0])
                self.put(self.new("ShaderNodeBsdfTransparent").outputs[0], mix.inputs[1])
                self.put(shader, mix.inputs[2])
                shader = mix.outputs[0]
            self.put(shader, self.new("ShaderNodeOutputMaterial").inputs[0])
            return self.mat

        def glow(self, pos, path, reach):
            """Soft falloff around a light that follows path(angle)."""
            l = self.new("ShaderNodeCombineXYZ")
            def move(a, l=l, path=path):
                for i, c in enumerate(path(a)):
                    l.inputs[i].default_value = c
            anim.append(move)
            d = self.m("DIVIDE", self.v("DISTANCE", pos, l.outputs[0]), reach)
            return self.m("EXPONENT", self.m("MULTIPLY", self.m("POWER", d, 1.5), -1.0)), l.outputs[0]

    full = [(0.0, dark), (.25, deep), (.62, mid), (1.0, light)]

    def sphere(rad, mat, scale=(1, 1, 1), loc=(0, 0, 0), rot=(0, 0, 0)):
        bpy.ops.mesh.primitive_uv_sphere_add(segments=96, ring_count=48, radius=rad, location=loc, rotation=rot)
        o = bpy.context.object
        o.scale = scale
        bpy.ops.object.shade_smooth()
        o.data.materials.append(mat)
        return o

    def backdrop(path, reach, gain, far, far_gain):
        """Inside wall of the marble: light pooling in one place, black elsewhere."""
        n = Nodes("backdrop")
        geo = n.new("ShaderNodeNewGeometry")
        # refraction squeezes the whole visible back wall into its middle, so aim there
        def onwall(p):
            return lambda a: (0.50*p(a)[0], 0.82, 0.50*p(a)[2])
        g, _ = n.glow(geo.outputs["Position"], onwall(path), reach)
        h, _ = n.glow(geo.outputs["Position"], onwall(far), 0.24)
        sh = n.add(n.emit(n.ramp(n.m("MULTIPLY", g, gain), full)), n.emit(accent, n.m("MULTIPLY", h, far_gain)))
        sphere(0.95, n.finish(sh, geo.outputs["Backfacing"]))

    def halo(path, reach, gain):
        """Light bleeding through the glass in front of everything (adds, never covers)."""
        n = Nodes("halo")
        geo = n.new("ShaderNodeNewGeometry")
        g, _ = n.glow(geo.outputs["Position"], lambda a: (path(a)[0], -0.62, path(a)[2]), reach)
        front = n.m("SUBTRACT", 1.0, geo.outputs["Backfacing"])
        sh = n.add(n.new("ShaderNodeBsdfTransparent").outputs[0],
                   n.emit(mid, n.m("MULTIPLY", n.m("MULTIPLY", g, gain), front)))
        sphere(0.97, n.finish(sh))

    def disc(y, mat):
        bpy.ops.mesh.primitive_circle_add(vertices=96, radius=math.sqrt(0.93**2 - y*y),
                                          fill_type="NGON", location=(0, y, 0), rotation=(math.pi/2, 0, 0))
        bpy.context.object.data.materials.append(mat)

    def body(title, path, reach, tint, clear, gain, soft=0.38):
        """Smoky solid: a gradient on the side facing the light, `clear` lets the glow through."""
        n = Nodes(title)
        geo = n.new("ShaderNodeNewGeometry")
        g, lpos = n.glow(geo.outputs["Position"], path, reach)
        # from the centre, not the surface: the light may pass through the body
        centre = n.new("ShaderNodeObjectInfo").outputs["Location"]
        to_l = n.v("NORMALIZE", n.v("SUBTRACT", lpos, centre))
        lam = n.smooth(n.v("DOT_PRODUCT", geo.outputs["Normal"], to_l), -0.55, 1.0)
        facing = n.m("ABSOLUTE", n.v("DOT_PRODUCT", geo.outputs["Normal"], geo.outputs["Incoming"]))
        rim = n.m("POWER", n.m("SUBTRACT", 1.0, facing), 1.6)
        lit = n.m("MULTIPLY", n.m("MULTIPLY", lam, g), gain)
        edge = n.m("MULTIPLY", n.m("MULTIPLY", rim, g), lam)
        sh = n.add(n.emit(n.ramp(lit, full)), n.emit(tint, n.m("MULTIPLY", edge, 1.1)))
        # silhouettes dissolve instead of ending in a hard outline
        solid = n.m("MULTIPLY", n.smooth(facing, 0.0, soft), 1.0 - clear)
        front = n.m("SUBTRACT", 1.0, geo.outputs["Backfacing"])
        return n.finish(sh, n.m("MULTIPLY", solid, front))

    if variant == 0:
        # eclipse: a light circles behind a black core; only a crescent of it ever shows
        def path(a):
            a += start
            return (0.60*math.cos(a), 0.42, 0.56*math.sin(a))
        def far(a):
            x, _, z = path(a + 0.5)
            return (-1.1*x, 0.5, -1.1*z)
        backdrop(path, 0.36, 1.15, far, 0.10)
        core = sphere(0.60, body("core", path, 0.60, mid, 0.0, 0.95), loc=(0, 0.0, 0))
        def sway(a):
            core.location = (-0.16*math.cos(a+start), 0.0, -0.16*math.sin(a+start))
        anim.append(sway)
        halo(path, 0.55, 0.30)

    elif variant == 1:
        # drift: big smoky bodies overlap and slide past each other around a slow light
        def path(a):
            a += start
            return (0.30*math.sin(a), 0.28 + 0.14*math.cos(a), 0.05 + 0.30*math.cos(a))
        def far(a):
            return (-0.55*math.cos(a+start), 0.55, -0.60)
        backdrop(path, 0.25, 0.72, far, 0.10)
        for i, (rad, scale, loc, rot, amp, turn, clear) in enumerate((
                (0.50, (1, .7, .80), (-.34, .22, -.30), (.3, .5, .2), .10, 0.0, .0),
                (0.46, (.75, .8, 1.1), (.42, .05, .02), (.1, -.5, .6), .11, 2.1, .05),
                (0.34, (1.3, .8, .75), (-.20, -.28, .36), (.4, .5, .1), .12, 4.0, .15))):
            mat = body("body%d" % i, path, 0.58, accent if i == 1 else mid, clear, 1.05, 0.85)
            o = sphere(rad, mat, scale, loc, rot)
            def bob(a, o=o, loc=loc, rot=rot, amp=amp, turn=turn):
                o.location = (loc[0] + amp*math.cos(a+turn), loc[1], loc[2] + amp*math.sin(a+turn))
                o.rotation_euler = (rot[0], rot[1] + 0.35*math.sin(a+turn), rot[2])
            anim.append(bob)
        halo(path, 0.50, 0.14)

    else:
        # veil: smoke curtains stacked in depth, glowing where the light passes behind them
        def path(a):
            a += start
            return (0.50*math.sin(a), 0.45, 0.16 + 0.22*math.cos(a))
        def far(a):
            return (0.3*math.cos(a), 0.5, -0.8)
        backdrop(path, 0.26, 0.70, far, 0.14)
        for i, (y, level, tilt, reach) in enumerate(((.38, .20, .95, .34), (.05, -.06, -.80, .30), (-.30, -.34, .55, .26))):
            n = Nodes("fold%d" % i)
            geo = n.new("ShaderNodeNewGeometry")
            pos = geo.outputs["Position"]
            shift = n.new("ShaderNodeCombineXYZ")
            noise = n.new("ShaderNodeTexNoise", noise_dimensions="4D")
            noise.inputs["Scale"].default_value = 1.0
            noise.inputs["Detail"].default_value = 0.0
            n.put(n.v("ADD", pos, shift.outputs[0]), noise.inputs["Vector"])
            sep = n.new("ShaderNodeSeparateXYZ"); n.put(pos, sep.inputs[0])
            lift = n.new("ShaderNodeValue")
            def roll(a, i=i, shift=shift, noise=noise, lift=lift):
                b = a + i*2.1
                shift.inputs[0].default_value = hue*5.3 + i*3.1 + 0.25*math.cos(b)
                noise.inputs["W"].default_value = 0.35*math.sin(b)
                lift.outputs[0].default_value = 0.07*math.sin(b)
            anim.append(roll)
            crest = n.m("ADD", n.m("MULTIPLY", n.m("SUBTRACT", noise.outputs["Fac"], 0.5), 1.3),
                        n.m("MULTIPLY", sep.outputs[0], tilt))
            crest = n.m("ADD", n.m("ADD", crest, level), lift.outputs[0])
            depth = n.m("SUBTRACT", crest, sep.outputs[2])        # > 0 below the crest
            g, _ = n.glow(pos, path, 0.68)
            fade = n.m("EXPONENT", n.m("DIVIDE", n.m("MULTIPLY", n.m("MAXIMUM", depth, 0.0), -1.0), reach))
            val = n.m("MULTIPLY", fade, n.m("ADD", 0.05, n.m("MULTIPLY", g, 1.0)))
            disc(y, n.finish(n.emit(n.ramp(val, full)), n.smooth(depth, -0.06, 0.10)))
        halo(path, 0.50, 0.10)

    # glass, room and key lights are those of ../marble.py so the highlights stay familiar
    glass = bpy.data.materials.new("glass"); glass.use_nodes = True
    b = glass.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (.97, .98, 1, 1)
    b.inputs["Transmission Weight"].default_value = 1.0
    b.inputs["Roughness"].default_value = 0.01
    b.inputs["IOR"].default_value = 1.48
    sphere(1.0, glass)

    w = bpy.data.worlds.new("room"); sc.world = w; w.use_nodes = True
    nt = w.node_tree; nt.nodes.clear()
    tc = nt.nodes.new("ShaderNodeTexCoord"); sp = nt.nodes.new("ShaderNodeSeparateXYZ")
    mr = nt.nodes.new("ShaderNodeMapRange"); mr.inputs["From Min"].default_value = -1
    rp = nt.nodes.new("ShaderNodeValToRGB"); e = rp.color_ramp.elements
    e[0].position = .3; e[0].color = (.004, .004, .006, 1)
    e[1].position = .62; e[1].color = (.015, .018, .025, 1)
    q = e.new(1.0); q.color = (.14, .16, .20, 1)   # dimmer sky than marble.py: less haze on top
    bg = nt.nodes.new("ShaderNodeBackground"); ow = nt.nodes.new("ShaderNodeOutputWorld")
    for a, c in ((tc.outputs["Generated"], sp.inputs[0]), (sp.outputs[2], mr.inputs["Value"]),
                 (mr.outputs[0], rp.inputs[0]), (rp.outputs[0], bg.inputs[0]), (bg.outputs[0], ow.inputs[0])):
        nt.links.new(a, c)

    for loc, energy, sz, col in (((-2.2, -2.6, 2.6), 55, 1.1, (1, 1, 1)), ((2.6, -1.2, -1.0), 25, .5, (.8, .85, 1))):
        l = bpy.data.lights.new("key", "AREA"); l.energy = energy; l.size = sz; l.color = col
        o = bpy.data.objects.new("key", l); sc.collection.objects.link(o)
        o.location = loc; o.rotation_euler = (-Vector(loc)).to_track_quat("-Z", "Y").to_euler()

    cam = bpy.data.cameras.new("cam"); cam.type = "ORTHO"; cam.ortho_scale = 2.04
    co = bpy.data.objects.new("cam", cam); sc.collection.objects.link(co); sc.camera = co
    co.location = (0, -6, 0); co.rotation_euler = (math.pi/2, 0, 0)

    sc.render.engine = "CYCLES"
    try:
        pr = bpy.context.preferences.addons["cycles"].preferences
        pr.compute_device_type = "METAL"; pr.get_devices()
        for d in pr.devices: d.use = True
        sc.cycles.device = "GPU"
    except Exception as ex:
        print("gpu:", ex)
    sc.cycles.samples = samples; sc.cycles.use_denoising = size > 100
    sc.cycles.transparent_max_bounces = 32; sc.cycles.max_bounces = 16; sc.cycles.transmission_bounces = 16
    sc.render.film_transparent = True
    sc.render.resolution_x = sc.render.resolution_y = size
    sc.render.resolution_percentage = 100
    sc.view_settings.view_transform = "Standard"
    sc.render.image_settings.file_format = "PNG"; sc.render.image_settings.color_mode = "RGBA"
    sc.render.image_settings.color_depth = "8"
    for f in range(0, frames, step):
        for fn in anim:
            fn(TAU * f / frames)
        sc.render.filepath = "%s/%s%d_%02d.png" % (out, name, variant, f)
        bpy.ops.render.render(write_still=True)


if __name__ == "__main__" and "--" in sys.argv:
    a = sys.argv[sys.argv.index("--")+1:]
    render(a[0], a[1], int(a[2]), int(a[3]), int(a[4]), int(a[5]) if len(a) > 5 else 0, int(a[6]) if len(a) > 6 else 1)
