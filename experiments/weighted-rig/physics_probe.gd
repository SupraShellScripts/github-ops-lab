extends SceneTree

func _initialize():
    call_deferred("probe")

func probe():
    var args=OS.get_cmdline_user_args()
    var out=args[0]
    var space=Node3D.new()
    root.add_child(space)
    var wall=StaticBody3D.new()
    space.add_child(wall)
    var sh=CollisionShape3D.new()
    sh.shape=BoxShape3D.new()
    sh.shape.size=Vector3(0.4,2.0,2.0)
    wall.add_child(sh)
    wall.collision_layer=1
    await physics_frame
    await physics_frame
    var state=space.get_world_3d().direct_space_state
    var rows=[]
    for width in [0.2,0.4,0.6]:
        for x in [-1.0,-0.45,-0.25,0.0,0.25,0.45,1.0]:
            var q=PhysicsShapeQueryParameters3D.new()
            var box=BoxShape3D.new()
            box.size=Vector3(width,0.5,0.5)
            q.shape=box
            q.transform=Transform3D(Basis.IDENTITY,Vector3(x,0,0))
            q.collision_mask=1
            q.margin=0.0
            var got=not state.intersect_shape(q,8).is_empty()
            var expected=abs(x)<(width+0.4)/2.0
            # Deliberately exclude tangency (contact convention differs).
            if abs(abs(x)-(width+0.4)/2.0)<0.00001: continue
            rows.append({"width":width,"x":x,"expected_overlap":expected,"actual_overlap":got})
            if got!=expected:
                push_error("native shape oracle disagreement "+str(rows[-1]))
                quit(1)
                return
    var f=FileAccess.open(out+"/physics_receipt.json",FileAccess.WRITE)
    f.store_string(JSON.stringify({"grade":"NATIVE_STATIC_SHAPE_QUERY_ONLY","version":Engine.get_version_info().string,"cases":rows.size(),"rows":rows}, "  ")+"\n")
    f.close()
    print("NATIVE_STATIC_SHAPE_QUERY=PASS")
    quit(0)
