"""Native Blender import, animated pose oracle, GLB export/reimport; original fixture."""
import bpy, math, json, sys, hashlib
from pathlib import Path
from mathutils import Vector
out=Path(sys.argv[sys.argv.index('--')+1]); source=out/'fixture.glb'
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def reset():bpy.ops.wm.read_factory_settings(use_empty=True)
def load(p):
    result=bpy.ops.import_scene.gltf(filepath=str(p));assert 'FINISHED' in result
    for n in ('FixtureRoot','HingePivot','WingPanel','SlidePanel','BaseBlock'):assert bpy.data.objects.get(n),n
    return bpy.context.scene

def inspect(scene):
    wing=bpy.data.objects['WingPanel'];hinge=bpy.data.objects['HingePivot'];slide=bpy.data.objects['SlidePanel']
    actions=[o.animation_data.action for o in (hinge,slide) if o.animation_data and o.animation_data.action]
    assert len(actions)==2,[(o.name,bool(o.animation_data)) for o in (hinge,slide)]
    start=min(float(a.frame_range[0]) for a in actions);end=max(float(a.frame_range[1]) for a in actions);assert end-start>1
    rows=[]
    for u in (0.,.25,.5,.75,1.):
        frame=start+(end-start)*u;scene.frame_set(math.floor(frame),subframe=frame-math.floor(frame));bpy.context.view_layer.update()
        rows.append({'u':u,'anchor':list(hinge.matrix_world.translation),'arm':list(wing.matrix_world.translation-hinge.matrix_world.translation),'slide':list(slide.matrix_world.translation)})
    a=Vector(rows[0]['arm']);b=Vector(rows[2]['arm']);s=Vector(rows[0]['slide'])
    assert all(abs(Vector(q['arm']).length-1)<1e-4 for q in rows),rows
    assert all((Vector(q['anchor'])-Vector(rows[0]['anchor'])).length<1e-5 for q in rows)
    assert abs(a.dot(b))<1e-4 and (a-Vector(rows[-1]['arm'])).length<1e-4,rows
    assert abs((Vector(rows[2]['slide'])-s).length-1.25)<1e-4 and (Vector(rows[-1]['slide'])-s).length<1e-4,rows
    assert abs(a.dot(Vector(rows[1]['arm']))-math.sqrt(.5))<1e-3,rows
    return rows,start,end
reset();scene=load(source);before,start,end=inspect(scene)
# Export the unaltered imported fixture before adding a review camera.
scene.frame_start=math.floor(start);scene.frame_end=math.ceil(end);scene.frame_set(math.floor(start)); target=out/'roundtrip.glb';kw={'filepath':str(target),'export_format':'GLB','export_animations':True}
props=bpy.ops.export_scene.gltf.get_rna_type().properties
if 'export_animation_mode' in props:
    modes={v.identifier for v in props['export_animation_mode'].enum_items}
    if 'SCENE' in modes:kw['export_animation_mode']='SCENE'
if 'export_frame_range' in props:kw['export_frame_range']=True
assert 'FINISHED' in bpy.ops.export_scene.gltf(**kw)
reset();scene=load(target);after,start,end=inspect(scene)
maxerr=max(abs(a-b) for p,q in zip(before,after) for k in ('anchor','arm','slide') for a,b in zip(p[k],q[k]));assert maxerr<1e-3,maxerr
(out/'blender_receipt.json').write_text(json.dumps({'grade':'NATIVE_SYNTHETIC_GLTF_ROUNDTRIP','version':bpy.app.version_string,'input_sha256':sha(source),'output_sha256':sha(target),'poses_before':before,'poses_after':after,'max_coordinate_error':maxerr},indent=2)+'\n')
# Native preview, deliberately only generic geometry.
for mat in bpy.data.materials:
    if mat.use_nodes:
        node=next((n for n in mat.node_tree.nodes if n.type=='BSDF_PRINCIPLED'),None)
        if node:mat.diffuse_color=node.inputs['Base Color'].default_value
bpy.ops.object.camera_add(location=(5,-7,5));camera=bpy.context.object;camera.rotation_euler=(Vector((.4,0,.5))-camera.location).to_track_quat('-Z','Y').to_euler();camera.data.type='ORTHO';camera.data.ortho_scale=6;scene.camera=camera
scene.render.engine='BLENDER_WORKBENCH';scene.display.shading.color_type='MATERIAL';scene.display.shading.light='STUDIO';scene.display.shading.show_shadows=True;scene.display.shading.show_cavity=True
scene.render.resolution_x=640;scene.render.resolution_y=480;scene.render.resolution_percentage=100;scene.render.image_settings.file_format='PNG'
for i in range(25):
    frame=start+(end-start)*i/24;scene.frame_set(math.floor(frame),subframe=frame-math.floor(frame));scene.render.filepath=str(out/f'frame_{i:03}.png');bpy.ops.render.render(write_still=True)
print('BLENDER_NATIVE_POSE_AND_ROUNDTRIP=PASS',maxerr)
