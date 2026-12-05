extends SceneTree

func _initialize():
    call_deferred("probe")

func check(ok: bool, message: String):
    if not ok:
        push_error(message)
        quit(1)
    return ok

func probe():
    var args = OS.get_cmdline_user_args()
    if not check(args.size() == 1, "output argument required"): return
    var out = args[0]
    var oracle = JSON.parse_string(FileAccess.get_file_as_string(out + "/oracle.json"))
    if not check(FileAccess.get_sha256(out + "/fixture.glb") == oracle.fixture_sha256, "fixture identity"): return
    var doc = GLTFDocument.new()
    var state = GLTFState.new()
    if not check(doc.append_from_file(out + "/fixture.glb",state) == OK, "native import"): return
    var scene = doc.generate_scene(state)
    if not check(scene != null, "scene generation"): return
    root.add_child(scene)
    var rigs = scene.find_children("*","Skeleton3D",true,false)
    var meshes = scene.find_children("*","MeshInstance3D",true,false)
    var players = scene.find_children("*","AnimationPlayer",true,false)
    if not check(rigs.size()==1 and meshes.size()==1 and players.size()==1,"missing native skin objects"): return
    var sk: Skeleton3D = rigs[0]
    var mi: MeshInstance3D = meshes[0]
    var player: AnimationPlayer = players[0]
    var skin = mi.skin
    if not check(sk.find_bone("RootJoint")>=0 and sk.find_bone("TipJoint")>=0 and skin!=null and skin.get_bind_count()==2,"bone or bind identity"): return
    var clips = []
    for name in player.get_animation_list():
        if name != "RESET": clips.append(name)
    if not check(clips.size()==1 and clips[0]=="BendCycle","clip identity"): return
    var duration = player.get_animation(clips[0]).length
    if not check(abs(duration-2.0)<0.01,"clip duration"): return
    var arrays = mi.mesh.surface_get_arrays(0)
    var verts = arrays[Mesh.ARRAY_VERTEX]
    var bones = arrays[Mesh.ARRAY_BONES]
    var weights = arrays[Mesh.ARRAY_WEIGHTS]
    if not check(verts.size()>0 and bones.size()==verts.size()*4 and weights.size()==bones.size(),"native vertex weight shape"): return
    player.play(clips[0])
    var rows = []
    for row in oracle.poses:
        player.seek(duration*row.u,true)
        sk.force_update_all_bone_transforms()
        var actual = []
        for i in range(verts.size()):
            var v = Vector3.ZERO
            var sum = 0.0
            for j in range(4):
                var wt = weights[4*i+j]
                if wt==0: continue
                var bind = bones[4*i+j]
                var bi = skin.get_bind_bone(bind)
                if bi<0: bi=sk.find_bone(skin.get_bind_name(bind))
                if not check(bi>=0,"bind index unresolved"): return
                v+=wt*(sk.global_transform*sk.get_bone_global_pose(bi)*skin.get_bind_pose(bind)*verts[i])
                sum+=wt
            if not check(abs(sum-1)<0.001,"weights not normalized"): return
            actual.append(v)
        var wanted=[]
        for v in row.vertices: wanted.append(Vector3(v[0],v[1],v[2]))
        var error=0.0
        for direction in [0,1]:
            var aa=actual if direction==0 else wanted
            var bb=wanted if direction==0 else actual
            for x in aa:
                var best=INF
                for y in bb:best=min(best,x.distance_to(y))
                error=max(error,best)
        if not check(error<0.002,"native skin matrix error "+str(error)): return
        var arr=[]
        for v in actual: arr.append([v.x,v.y,v.z])
        rows.append({"u":row.u,"vertices":arr,"symmetric_vertex_error_m":error})
    var f=FileAccess.open(out+"/godot_skin_receipt.json",FileAccess.WRITE)
    f.store_string(JSON.stringify({"grade":"NATIVE_IMPORTED_SKIN_CPU_MATRIX_ORACLE","version":Engine.get_version_info().string,"fixture_sha256":oracle.fixture_sha256,"poses":rows}, "  ")+"\n")
    f.close()
    print("GODOT_WEIGHTED_SKIN=PASS")
    quit(0)
