# Compare actual wing stations to symmetric *opened* plan drawings.
# The only scale comes from the staged longitudinal body. There is no
# aircraft catalogue and nothing here can apply or approve a repair.
extends RefCounted

const GUIDE := """
The following estimates compare the staged geometry to a symmetric, nose-left drawing. Check the orientation, identity and units visually before using them. Rows are [distance outboard, reference leading edge Z, reference trailing edge Z, model leading edge Z, model trailing edge Z] in scene units, averaged over both sides. These are approximate samples from the drawing's fill, not manufacturer dimensions. Ignore isolated noise such as a fairing or a dimension label cutting a wing. For faithful replicas, a consistent displacement over several stations is a material likeness problem. Flag it and give the direction and amount of correction. Disregard a mismatched drawing or a deliberate design change.
When supplied, suggested_wing_shift_z is a signed adjustment to the main wings (+Z is forward). Correct both sides. Move tips and fairings with the wings, adjust pylon and strut attachments, and preserve the verified engine and wheel stations.
"""

static func measure(scene,parts: Dictionary) -> Dictionary:
	var body:=AABB()
	var foils:=[]
	for id in parts:
		var n: Dictionary=scene.descriptions[id]
		var bounds: AABB=parts[id].bounds
		var pose: Transform3D=scene.objects[id].global_transform
		if n.shape=="loft" and n.get("axis")=="z" and bounds.size.z>body.size.z and pose.basis.z.normalized().z>0.999:
			body=bounds
		if n.shape!="airfoil" or n.axis!="x" or absf(pose.basis.x.normalized().x)<0.999 or pose.basis.z.normalized().z<0.999:
			continue
		var strip:=[]
		for s in n.sections:
			var leading: Vector3=pose*Vector3(s[0],s[1],s[2]+0.5*s[4])
			var trailing: Vector3=pose*Vector3(s[0],s[1],s[2]-0.5*s[4])
			strip.append(Vector3(leading.x,leading.z,trailing.z))
		if strip[0].x>strip[-1].x: strip.reverse()
		foils.append(strip)
	if not foils or not body.has_volume() or body.size.z<2.5*body.size.x: return {}
	return {"length":body.size.z,"nose":body.end.z,"center":body.get_center().x,"foils":foils}

# Interpolate the same straight strips used by the renderer. A shorter,
# separate stabilizer behind the wing must not count toward wing chord.
static func edges(foils: Array,x: float) -> Vector2:
	var best:=Vector2.ZERO
	for strip in foils:
		for i in range(1,strip.size()):
			var a: Vector3=strip[i-1]
			var b: Vector3=strip[i]
			if x<a.x or x>b.x or b.x<=a.x: continue
			var hit:=a.lerp(b,(x-a.x)/(b.x-a.x))
			if hit.y-hit.z>best.x-best.y: best=Vector2(hit.y,hit.z)
			break
	return best

# Give a revision the same comparison that its reviewer will see. Only the
# user's *starting* scene and figures retrieved in this turn are available.
static func before_edit(model: Dictionary,records: Array) -> String:
	var fit:=compare(model,records)
	if not fit: return ""
	var left:=INF
	var right:=-INF
	for foil in model.foils:
		left=minf(left,foil.front().x)
		right=maxf(right,foil.back().x)
	fit.starting_body_length=snappedf(model.length,0.001)
	fit.starting_wing_span=snappedf(right-left,0.001)
	return "Comparison for the starting scene, before any edits. "+GUIDE+JSON.stringify(fit)+"""
Check the printed overall length and span on the actual pages. When revising this model from those drawings, include both dimensions with their page citations in reply, even if the overall scale stays unchanged. Never cite a scene measurement as a printed value. When moving or reshaping a part, inspect everything mounted on it. Include the affected hardware in your changes so it remains attached."""

static func compare(model: Dictionary,records: Array) -> Dictionary:
	if not model: return {}
	var unit: float=model.length/100
	# Consider only measurements accompanying a recently supplied image.
	var remaining:=3
	for index in range(records.size()-1,-1,-1):
		var doc: Dictionary=records[index].result
		if not doc.has("figure") or not doc.has("source"): continue
		if remaining<=0: break
		remaining-=1
		if not doc.get("profiles") is Array: continue
		for profile in doc.profiles.slice(0,3):
			if not profile is Dictionary or not profile.get("cross_sections_percent") is Array: continue
			var rows:=[]
			var signed:=0.0
			var absolute:=0.0
			for s in profile.cross_sections_percent.slice(0,32):
				if not s is Array or s.size()!=3 or not s.all(func(v):return (v is float or v is int) and v>=0 and v<=100): continue
				if s[1]>=s[2]: continue
				var x: float=s[0]*unit
				var a:=edges(model.foils,model.center+x)
				var b:=edges(model.foils,model.center-x)
				if a==Vector2.ZERO or b==Vector2.ZERO or a.distance_to(b)>unit*2: continue
				var actual:=(a+b)*0.5
				var target:=Vector2(model.nose-s[1]*unit,model.nose-s[2]*unit)
				var error:=target-actual
				if error.length()>unit*16: continue
				signed+=(error.x+error.y)*0.5
				absolute+=(absf(error.x)+absf(error.y))*0.5
				rows.append([x,target.x,target.y,actual.x,actual.y].map(func(v):return snappedf(v,0.001)))
			if rows.size()<5 or rows[-1][0]-rows[0][0]<unit*14: continue
			var result:={"source":doc.source,"stations":rows,"mean_edge_error":snappedf(absolute/rows.size(),0.001)}
			if absf(signed)>unit*2*rows.size() and absf(signed)>0.7*absolute:
				result.suggested_wing_shift_z=snappedf(signed/rows.size(),0.001)
			return result
	return {}
