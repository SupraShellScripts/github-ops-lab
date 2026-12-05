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
    if not check(args.size() == 1, "missing output argument"): return
    var out = args[0]
    var document = GLTFDocument.new()
    var state = GLTFState.new()
    if not check(document.append_from_file(out + "/fixture.glb", state) == OK, "native GLB import failed"): return
    var fixture = document.generate_scene(state)
    if not check(fixture != null, "scene creation failed"): return
    root.add_child(fixture)
    var hinge = fixture.find_child("HingePivot", true, false)
    var wing = fixture.find_child("WingPanel", true, false)
    var slide = fixture.find_child("SlidePanel", true, false)
    var player = fixture.find_child("AnimationPlayer", true, false)
    if not check(hinge != null and wing != null and slide != null and player != null, "semantic rig or animation player missing"): return
    var clips = player.get_animation_list()
    var selected = []
    for candidate in clips:
        if candidate != "RESET": selected.append(candidate)
    if not check(selected.size() == 1, "UNSYNCED_CLIPS count=" + str(selected.size())): return
    var clip = selected[0]
    if not check(clip == "Cycle", "unexpected clip identity"): return
    var length = player.get_animation(clip).length
    if not check(abs(length - 2.0) < 0.1, "unexpected duration"): return
    player.play(clip)
    var rows = []
    var initial_arm = Vector3.ZERO
    var initial_slide = Vector3.ZERO
    var initial_anchor = Vector3.ZERO
    for u in [0.0, 0.25, 0.5, 0.75, 1.0]:
        player.seek(length * u, true)
        var arm = wing.global_position - hinge.global_position
        var position = slide.global_position
        var anchor = hinge.global_position
        if u == 0.0:
            initial_arm = arm
            initial_slide = position
            initial_anchor = anchor
        if not check(abs(arm.length() - 1.0) < 0.001 and anchor.distance_to(initial_anchor) < 0.001, "anchor drift or arm length changed"): return
        if u == 0.25 and not check(abs(initial_arm.dot(arm) - sqrt(0.5)) < 0.002, "interpolation mismatch"): return
        if u == 0.5 and not check(abs(initial_arm.dot(arm)) < 0.002 and abs(initial_slide.distance_to(position) - 1.25) < 0.002, "midpoint pose mismatch"): return
        if u == 1.0 and not check(arm.distance_to(initial_arm) < 0.002 and position.distance_to(initial_slide) < 0.002, "cycle closure mismatch"): return
        rows.append({"u":u,"arm":[arm.x,arm.y,arm.z],"slide":[position.x,position.y,position.z],"anchor":[anchor.x,anchor.y,anchor.z]})
    var f = FileAccess.open(out + "/godot_receipt.json", FileAccess.WRITE)
    if not check(f != null, "receipt output failed"): return
    f.store_string(JSON.stringify({"grade":"NATIVE_SYNTHETIC_GLTF_PLAYBACK", "version":Engine.get_version_info().string,"input_sha256":FileAccess.get_sha256(out + "/fixture.glb"),"duration_s":length,"clip_count":selected.size(),"clip":clip,"poses":rows}, "  ") + "\n")
    f.close()
    print("GODOT_NATIVE_POSE=PASS")
    quit(0)
