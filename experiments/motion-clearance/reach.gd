extends SceneTree

func _initialize():
    call_deferred("probe")

func probe():
    var out=OS.get_cmdline_user_args()[0]
    var base=Node3D.new()
    root.add_child(base)
    var elbow=Node3D.new()
    base.add_child(elbow)
    var tip=Node3D.new()
    elbow.add_child(tip)
    var l1=0.7
    var l2=0.4
    elbow.position=Vector3(l1,0,0)
    tip.position=Vector3(l2,0,0)
    var rows=[]
    var mismatches=0
    for radius in [0.1,0.35,0.6,0.9,1.05,1.2]:
        for angle in [-1.0,0.0,0.8]:
            for branch in [-1,1]:
                var reachable=radius>=abs(l1-l2) and radius<=l1+l2
                var c=(radius*radius-l1*l1-l2*l2)/(2*l1*l2)
                var accepted=c>=-1.0 and c<=1.0
                var error=-1.0
                if accepted:
                    var b=branch*acos(clamp(c,-1.0,1.0))
                    var a=angle-atan2(l2*sin(b),l1+l2*cos(b))
                    base.rotation.z=a
                    elbow.rotation.z=b
                    var target=Vector3(radius*cos(angle),radius*sin(angle),0)
                    error=tip.global_position.distance_to(target)
                var ok=(accepted==reachable and (not accepted or error<0.00001))
                if not ok:mismatches+=1
                rows.append({"radius":radius,"angle":angle,"branch":branch,"reachable":reachable,"accepted":accepted,"error_m":error,"ok":ok})
    var f=FileAccess.open(out+"/receipt.json",FileAccess.WRITE)
    f.store_string(JSON.stringify({"grade":"NATIVE_TWO_LINK_POSITION_ORACLE_ONLY","version":Engine.get_version_info().string,"cases":rows.size(),"mismatches":mismatches,"rows":rows},"  ")+"\n")
    f.close()
    quit(0 if mismatches==0 else 1)
