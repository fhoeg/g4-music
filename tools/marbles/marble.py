# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
# Renders the G4 Chat marbles with Blender:
#   blender -b --factory-startup -P marble.py -- COLOUR OUTDIR SIZE FRAMES SAMPLES VARIANT
import bpy, sys, math
from mathutils import Vector
argv = sys.argv[sys.argv.index("--")+1:]
name, out, size, frames, samples = argv[0], argv[1], int(argv[2]), int(argv[3]), int(argv[4])
variant = int(argv[5]) if len(argv) > 5 else 0
import random
rng = random.Random(1000*variant + sum(map(ord, name)))
# the eye of the swirl sits somewhere off the middle, differently per variant
ang0 = rng.uniform(0, 2*math.pi); d0 = rng.uniform(0.22, 0.38)
CX, CZ = d0*math.cos(ang0), d0*math.sin(ang0)

def pal(dark, deep, mid, light): return [dark, deep, mid, light]
STYLE = {
 "blue":   dict(c=pal((0.001,0.002,0.012),(0.002,0.015,0.30),(0.01,0.20,0.85),(0.25,0.65,1.0)), arms=3, twist=2.6, seed=1),
 "amber":  dict(c=pal((0.010,0.001,0.0),(0.28,0.004,0.0),(0.95,0.09,0.0),(1.0,0.50,0.03)), arms=2, twist=3.4, seed=4),
 "green":  dict(c=pal((0.000,0.008,0.004),(0.0,0.10,0.035),(0.03,0.48,0.10),(0.45,0.95,0.35)), arms=4, twist=1.9, seed=9),
 "red":    dict(c=pal((0.008,0.0,0.001),(0.20,0.0,0.004),(0.80,0.008,0.012),(1.0,0.22,0.10)), arms=3, twist=3.0, seed=2),
 "violet": dict(c=pal((0.005,0.0,0.012),(0.07,0.004,0.20),(0.32,0.05,0.70),(0.75,0.45,1.0)), arms=2, twist=2.4, seed=6),
 "teal":   dict(c=pal((0.0,0.006,0.009),(0.0,0.07,0.12),(0.0,0.45,0.52),(0.50,0.95,0.90)), arms=3, twist=2.2, seed=11),
 "gold":   dict(c=pal((0.008,0.004,0.0),(0.18,0.07,0.0),(0.75,0.45,0.02),(1.0,0.90,0.40)), arms=4, twist=2.8, seed=13),
 "silver": dict(c=pal((0.004,0.005,0.007),(0.06,0.07,0.09),(0.35,0.40,0.48),(0.90,0.94,1.0)), arms=3, twist=3.2, seed=17),
}[name]
STYLE = dict(STYLE)
if variant:   # variants also differ in the number of arms and the curl
    STYLE["arms"] = 2 + (STYLE["arms"] - 2 + variant) % 3
    STYLE["twist"] *= rng.uniform(0.8, 1.3)

bpy.ops.wm.read_factory_settings(use_empty=True)
sc = bpy.context.scene

def N(nt, t, **kw):
    n = nt.nodes.new(t)
    for k,v in kw.items(): setattr(n,k,v)
    return n
def math_(nt, op, a, b=None):
    n = N(nt,"ShaderNodeMath", operation=op)
    for i,v in enumerate((a,b)):
        if v is None: continue
        if isinstance(v,(int,float)): n.inputs[i].default_value = v
        else: nt.links.new(v, n.inputs[i])
    return n.outputs[0]

def swirl_material(depth, shift, opacity):
    m = bpy.data.materials.new("swirl%d"%int(shift*10)); m.use_nodes=True; nt=m.node_tree; nt.nodes.clear()
    tc = N(nt,"ShaderNodeTexCoord")
    noise = N(nt,"ShaderNodeTexNoise"); noise.inputs["Scale"].default_value=1.9; noise.inputs["Detail"].default_value=3
    off = N(nt,"ShaderNodeMapping"); off.inputs["Location"].default_value=(STYLE["seed"]+shift+variant*3.7,0,0)
    nt.links.new(tc.outputs["Object"], off.inputs["Vector"]); nt.links.new(off.outputs[0], noise.inputs["Vector"])
    sep = N(nt,"ShaderNodeSeparateXYZ"); nt.links.new(tc.outputs["Object"], sep.inputs[0])
    x,y,z = sep.outputs
    edge_r = math_(nt,"SQRT", math_(nt,"ADD", math_(nt,"MULTIPLY",x,x), math_(nt,"MULTIPLY",z,z)))
    x = math_(nt,"SUBTRACT", x, CX); z = math_(nt,"SUBTRACT", z, CZ)
    ang = math_(nt,"ARCTAN2", z, x)
    r = math_(nt,"SQRT", math_(nt,"ADD", math_(nt,"MULTIPLY",x,x), math_(nt,"MULTIPLY",z,z)))
    phase = N(nt,"ShaderNodeValue"); phase.name="phase"
    a = math_(nt,"ADD", math_(nt,"MULTIPLY",ang,STYLE["arms"]), math_(nt,"MULTIPLY",math_(nt,"LOGARITHM",math_(nt,"ADD",r,0.06),2.718),STYLE["twist"]*2.0))
    a = math_(nt,"ADD", a, math_(nt,"MULTIPLY", math_(nt,"SUBTRACT",noise.outputs["Fac"],0.5), 1.7))
    a = math_(nt,"ADD", a, phase.outputs[0]); a = math_(nt,"ADD", a, shift)
    wave = math_(nt,"ADD", math_(nt,"MULTIPLY", math_(nt,"SINE",a), 0.5), 0.5)
    ramp = N(nt,"ShaderNodeValToRGB"); els=ramp.color_ramp.elements
    c=STYLE["c"]
    els[0].position=0.28; els[0].color=(*c[0],1); els[1].position=0.40; els[1].color=(*c[1],1)
    e=els.new(0.62); e.color=(*c[2],1); e=els.new(0.70); e.color=(*c[0],1); e=els.new(0.78); e.color=(*c[1],1); e=els.new(0.90); e.color=(*c[2],1); e=els.new(0.985); e.color=(*c[3],1)
    nt.links.new(wave, ramp.inputs[0])
    # glitter
    vor = N(nt,"ShaderNodeTexVoronoi"); vor.inputs["Scale"].default_value=30
    nt.links.new(tc.outputs["Object"], vor.inputs["Vector"])
    spark = math_(nt,"MULTIPLY", math_(nt,"LESS_THAN", vor.outputs["Distance"], 0.27), math_(nt,"LESS_THAN", wave, 0.36))
    emit = N(nt,"ShaderNodeEmission"); nt.links.new(ramp.outputs[0], emit.inputs["Color"])
    emit.inputs["Strength"].default_value=1.0
    add = N(nt,"ShaderNodeEmission"); add.inputs["Color"].default_value=(*c[3],1)
    nt.links.new(math_(nt,"MULTIPLY",spark,0.55), add.inputs["Strength"])
    both = N(nt,"ShaderNodeAddShader"); nt.links.new(emit.outputs[0],both.inputs[0]); nt.links.new(add.outputs[0],both.inputs[1])
    # ribbons: clear gaps between arms, soft fade towards the rim
    edge = N(nt,"ShaderNodeMapRange", interpolation_type="SMOOTHSTEP")
    edge.inputs["From Min"].default_value=0.55; edge.inputs["From Max"].default_value=0.92
    edge.inputs["To Min"].default_value=1.0; edge.inputs["To Max"].default_value=0.0
    nt.links.new(math_(nt,"ADD", edge_r, math_(nt,"MULTIPLY", math_(nt,"SUBTRACT",noise.outputs["Fac"],0.5),0.5)), edge.inputs["Value"])
    body = N(nt,"ShaderNodeMapRange", interpolation_type="SMOOTHSTEP")
    body.inputs["From Min"].default_value=0.02; body.inputs["From Max"].default_value=0.22
    nt.links.new(wave, body.inputs["Value"])
    alpha = math_(nt,"MULTIPLY", math_(nt,"MULTIPLY", edge.outputs[0], body.outputs[0]), opacity)
    tr = N(nt,"ShaderNodeBsdfTransparent"); mix = N(nt,"ShaderNodeMixShader")
    nt.links.new(alpha, mix.inputs[0]); nt.links.new(tr.outputs[0], mix.inputs[1]); nt.links.new(both.outputs[0], mix.inputs[2])
    outn = N(nt,"ShaderNodeOutputMaterial"); nt.links.new(mix.outputs[0], outn.inputs[0])
    return m, phase

def sphere(rad, mat, scale=(1,1,1), loc=(0,0,0), rot=(0,0,0)):
    bpy.ops.mesh.primitive_uv_sphere_add(segments=96, ring_count=48, radius=rad, location=loc, rotation=rot)
    o=bpy.context.object; o.scale=scale; bpy.ops.object.shade_smooth(); o.data.materials.append(mat); return o

phases=[]
# three tilted, bowl-shaped layers give the depth of a real marble
for i,(rad,ys,y,tilt,shift,op) in enumerate([(0.86,0.38,-0.12,0.22,0.0,1.0),(0.80,0.55,0.20,-0.30,2.1,0.9),(0.74,0.75,0.05,0.12,4.2,0.55)]):
    m,p = swirl_material(y, shift, op); phases.append(p)
    sphere(rad, m, scale=(1,ys,1), loc=(0,y,0), rot=(tilt,0,tilt*0.6))

# dark heart, seen through the gaps
core=bpy.data.materials.new("back"); core.use_nodes=True; nt=core.node_tree; nt.nodes.clear()
e=N(nt,"ShaderNodeEmission"); c=STYLE["c"][1]; e.inputs["Color"].default_value=(c[0]*0.04,c[1]*0.04,c[2]*0.04,1)
o_=N(nt,"ShaderNodeOutputMaterial"); nt.links.new(e.outputs[0],o_.inputs[0])
sphere(0.93, core, scale=(1,0.12,1), loc=(0,0.62,0))

glass=bpy.data.materials.new("glass"); glass.use_nodes=True; b=glass.node_tree.nodes["Principled BSDF"]
b.inputs["Base Color"].default_value=(0.97,0.98,1.0,1); b.inputs["Transmission Weight"].default_value=1.0
b.inputs["Roughness"].default_value=0.01; b.inputs["IOR"].default_value=1.48
sphere(1.0, glass)

w=bpy.data.worlds.new("w"); sc.world=w; w.use_nodes=True; nt=w.node_tree; nt.nodes.clear()
tc=N(nt,"ShaderNodeTexCoord"); sp=N(nt,"ShaderNodeSeparateXYZ"); nt.links.new(tc.outputs["Generated"],sp.inputs[0])
rp=N(nt,"ShaderNodeValToRGB"); els=rp.color_ramp.elements; els[0].position=0.3; els[0].color=(0.004,0.004,0.006,1); els[1].position=0.62; els[1].color=(0.015,0.018,0.025,1); q=els.new(1.0); q.color=(0.45,0.5,0.6,1)
mr=N(nt,"ShaderNodeMapRange"); mr.inputs["From Min"].default_value=-1; nt.links.new(sp.outputs[2],mr.inputs["Value"]); nt.links.new(mr.outputs[0],rp.inputs[0])
bg=N(nt,"ShaderNodeBackground"); nt.links.new(rp.outputs[0],bg.inputs[0]); ow=N(nt,"ShaderNodeOutputWorld"); nt.links.new(bg.outputs[0],ow.inputs[0])

def area(loc, energy, size_, color=(1,1,1)):
    l=bpy.data.lights.new("a","AREA"); l.energy=energy; l.size=size_; l.color=color
    o=bpy.data.objects.new("a",l); sc.collection.objects.link(o); o.location=loc
    o.rotation_euler=(-Vector(loc)).to_track_quat("-Z","Y").to_euler()
area((-2.2,-2.6,2.6), 55, 1.1)
area((2.6,-1.2,-1.0), 25, 0.5, c if False else (0.8,0.85,1))
area((0.6,2.4,-2.4), 120, 1.0, tuple(min(1,v*1.5+0.2) for v in STYLE["c"][2]))

cam=bpy.data.cameras.new("c"); cam.type="ORTHO"; cam.ortho_scale=2.04
co=bpy.data.objects.new("c",cam); sc.collection.objects.link(co); sc.camera=co
co.location=(0,-6,0); co.rotation_euler=(math.pi/2,0,0)

sc.render.engine="CYCLES"
try:
    pr=bpy.context.preferences.addons["cycles"].preferences; pr.compute_device_type="METAL"; pr.get_devices()
    for d in pr.devices: d.use=True
    sc.cycles.device="GPU"
except Exception as ex: print("gpu:",ex)
sc.cycles.samples=samples; sc.cycles.use_denoising=True
sc.cycles.transparent_max_bounces=32; sc.cycles.max_bounces=16; sc.cycles.transmission_bounces=16
sc.render.film_transparent=True
sc.render.resolution_x=sc.render.resolution_y=size
sc.view_settings.view_transform="Standard"
sc.render.image_settings.file_format="PNG"; sc.render.image_settings.color_mode="RGBA"
for f in range(frames):
    for p in phases: p.outputs[0].default_value = -2*math.pi*f/frames
    sc.render.filepath="%s/%s%d_%02d.png"%(out,name,variant,f)
    bpy.ops.render.render(write_still=True)
