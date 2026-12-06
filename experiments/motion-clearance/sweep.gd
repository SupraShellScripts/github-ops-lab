extends SceneTree

func _initialize():
    call_deferred("probe")

func probe():
    var out=OS.get_cmdline_user_args()[0]
    var space=Node3D.new()
    root.add_child(space)
    var wall=StaticBody3D.new()
    space.add_child(wall)
    var shape=CollisionShape3D.new()
    var box=BoxShape3D.new()
    box.size=Vector3(0.4,2.0,2.0)
    shape.shape=box
    wall.add_child(shape)
    wall.collision_layer=1
    await physics_frame
    await physics_frame
    var state=space.get_world_3d().direct_space_state
    var rows=[]
    for width in [0.2,0.4,0.6]:
        for direction in [-1,1]:
            for travel in [0.2,1.3,2.4]:
                for z in [0.0,2.0]:
                    var q=PhysicsShapeQueryParameters3D.new()
                    var body=BoxShape3D.new()
                    body.size=Vector3(width,0.3,0.3)
                    q.shape=body
                    q.transform=Transform3D(Basis.IDENTITY,Vector3(-1.2*direction,0,z))
                    q.motion=Vector3(travel*direction,0,0)
                    q.collision_mask=1
                    q.margin=0.0
                    var fractions=state.cast_motion(q)
                    var expected_fraction=1.0
                    if z==0.0:
                        expected_fraction=min(1.0,(1.2-(width+0.4)/2.0)/travel)
                    var expected_hit=expected_fraction<1.0
                    var hit=fractions[0]<0.9999
                    var ok=(hit==expected_hit and abs(fractions[0]-expected_fraction)<=0.025 and abs(fractions[1]-expected_fraction)<=0.025)
                    rows.append({"width":width,"direction":direction,"travel":travel,"z":z,"expected":expected_fraction,"safe":fractions[0],"unsafe":fractions[1],"ok":ok})
                    if not ok:
                        push_error("sweep oracle mismatch "+str(rows[-1]))
    var mismatches=0
    var missed_endpoint=0
    for row in rows:
        if not row.ok: mismatches+=1
        if row.expected<1.0 and row.travel==2.4: missed_endpoint+=1
    var f=FileAccess.open(out+"/receipt.json",FileAccess.WRITE)
    f.store_string(JSON.stringify({"grade":"NATIVE_BOX_CAST_ONLY","version":Engine.get_version_info().string,"cases":rows.size(),"mismatches":mismatches,"endpoints_clear_but_sweep_hits":missed_endpoint,"rows":rows}, "  ")+"\n")
    f.close()
    quit(0 if mismatches==0 else 1)
