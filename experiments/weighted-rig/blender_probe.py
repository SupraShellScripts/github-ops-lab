"""Actual native evaluated skin vertices, not only bone transforms."""
import bpy,math,json,sys,hashlib
from pathlib import Path
from mathutils import Vector
out=Path(sys.argv[sys.argv.index('--')+1]);oracle=json.loads((out/'oracle.json').read_text())
assert hashlib.sha256((out/'fixture.glb').read_bytes()).hexdigest()==oracle['fixture_sha256']
bpy.ops.wm.read_factory_settings(use_empty=True)
assert 'FINISHED' in bpy.ops.import_scene.gltf(filepath=str(out/'fixture.glb'))
scene=bpy.context.scene
arms=[o for o in scene.objects if o.type=='ARMATURE'];all_meshes=[o for o in scene.objects if o.type=='MESH'];meshes=[o for o in all_meshes if any(m.type=='ARMATURE' for m in o.modifiers)]
print('NATIVE_OBJECT_INVENTORY',[(o.name,o.type,len(o.data.vertices) if o.type=='MESH' else None,[m.type for m in o.modifiers]) for o in scene.objects],flush=True)
assert len(arms)==len(meshes)==1,(len(arms),len(meshes))
# Blender may create a non-surface importer helper mesh. Do not ignore a visible surface.
shapes={b.custom_shape for rig in arms for b in rig.pose.bones if b.custom_shape is not None}
extras=[o for o in all_meshes if o not in meshes]
print('CUSTOM_SHAPE_INVENTORY',[(o.name,o in shapes,[c.name for c in o.users_collection]) for o in extras],flush=True)
assert all(o in shapes or o.hide_render or len(o.data.polygons)==0 for o in extras),[(o.name,o in shapes,len(o.data.polygons),o.hide_render) for o in extras]
# Only importer-owned bone display geometry may be excluded from this review camera.
for o in extras:
    if o in shapes:o.hide_render=True
arm=arms[0];mesh=meshes[0];assert set(arm.data.bones.keys())=={'RootJoint','TipJoint'}
assert any(m.type=='ARMATURE' for m in mesh.modifiers)
assert arm.animation_data and arm.animation_data.action
start,end=map(float,arm.animation_data.action.frame_range)
assert end>start
rows=[]
for row in oracle['poses']:
    frame=start+(end-start)*row['u'];scene.frame_set(math.floor(frame),subframe=frame-math.floor(frame));bpy.context.view_layer.update()
    ev=mesh.evaluated_get(bpy.context.evaluated_depsgraph_get());mm=ev.to_mesh()
    actual=[list(ev.matrix_world @ v.co) for v in mm.vertices];ev.to_mesh_clear()
    want=[(x,-z,y) for x,y,z in row['vertices']]
    err=max(max(min((Vector(a)-Vector(b)).length for b in want) for a in actual),max(min((Vector(a)-Vector(b)).length for a in actual) for b in want))
    assert err<.002,(row['u'],err,actual,want)
    rows.append(dict(u=row['u'],vertices=actual,symmetric_vertex_error_m=err))
assert rows[0]['vertices']!=rows[2]['vertices']
(out/'blender_skin_receipt.json').write_text(json.dumps(dict(grade='NATIVE_EVALUATED_SYNTHETIC_SKIN',version=bpy.app.version_string,fixture_sha256=oracle['fixture_sha256'],bones=list(arm.data.bones.keys()),poses=rows,max_error_m=max(x['symmetric_vertex_error_m'] for x in rows)),indent=2)+'\n')
# Visual product is actual native evaluated mesh animation.
for mat in bpy.data.materials:
    if mat.use_nodes:
        node=next((n for n in mat.node_tree.nodes if n.type=='BSDF_PRINCIPLED'),None)
        if node:mat.diffuse_color=node.inputs['Base Color'].default_value
bpy.ops.object.camera_add(location=(3,-6,3));camera=bpy.context.object;camera.rotation_euler=(Vector((0,0,1))-camera.location).to_track_quat('-Z','Y').to_euler();camera.data.type='ORTHO';camera.data.ortho_scale=3.0;scene.camera=camera
scene.render.engine='BLENDER_WORKBENCH';scene.display.shading.color_type='MATERIAL';scene.display.shading.light='STUDIO';scene.display.shading.show_cavity=True
scene.render.resolution_x=640;scene.render.resolution_y=480;scene.render.resolution_percentage=100;scene.render.image_settings.file_format='PNG'
for i in range(25):
    f=start+(end-start)*i/24;scene.frame_set(math.floor(f),subframe=f-math.floor(f));scene.render.filepath=str(out/f'frame_{i:03}.png');bpy.ops.render.render(write_still=True)
print('NATIVE_WEIGHTED_SKIN=PASS')
