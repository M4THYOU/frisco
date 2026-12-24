extends RefCounted
const Detail = preload("res://views/precision_mesh.gd")

# These are geometry primitives. The project stores their composition, never
# engine resource paths, compiled scripts, shaders or deserialized Objects.
# Only names from this application-owned directory can refer to a texture.
# Never interpret a model-supplied string as a resource path.
static var textures: Dictionary={}
static func materials() -> Dictionary:
	if textures.is_empty():
		const ROOT := "res://views/textures/"
		for file in ResourceLoader.list_directory(ROOT):
			if file.get_extension() in ["svg","png","webp"]:
				textures[file.get_basename()]=ROOT+file
	return textures

static func vec(a: Array) -> Vector3:
	return Vector3(a[0],a[1],a[2])

static func globe(point: Array) -> Vector3:
	var lat := deg_to_rad(point[0])
	var lon := deg_to_rad(point[1])
	return Vector3(cos(lat)*sin(lon),sin(lat),cos(lat)*cos(lon))

static func line_points(spec: Dictionary) -> PackedVector3Array:
	var points:=PackedVector3Array()
	if spec.shape=="arc":
		var a:=globe(spec.points[0])
		var b:=globe(spec.points[1])
		var radius: float=maxf(0.001,spec.get("radius",1))
		var lift: float=spec.get("lift",radius*0.15)
		var angle:=a.angle_to(b)
		var axis:=a.cross(b)
		if axis.length()<0.00001: axis=a.cross(Vector3.UP if absf(a.y)<0.9 else Vector3.RIGHT)
		axis=axis.normalized()
		for i in 49:
			var t:=float(i)/48.0
			points.append(a.rotated(axis,angle*t)*(radius+lift*sin(t*PI)))
	else:
		for point in spec.points: points.append(vec(point))
	return points

static func triangle(st: SurfaceTool,a: Vector3,b: Vector3,c: Vector3):
	var normal: Vector3=(c-a).cross(b-a).normalized()
	if normal.is_zero_approx(): return
	st.set_normal(normal)
	st.add_vertex(a)
	st.add_vertex(b)
	st.add_vertex(c)

# A sequence of closed sections avoids seams between separately positioned
# primitives. Keep the two transverse diameters in coordinate order.
const SIDES := 32

static func on_ring(section: Array,axis: String,theta: float,scale:=1.0) -> Vector3:
	var a: float = cos(theta)*section[3]*scale*0.5
	var b: float = sin(theta)*section[4]*scale*0.5
	var center := vec(section)
	if axis=="z": return center+Vector3(a,b,0)
	if axis=="x": return center+Vector3(0,a,b)
	return center+Vector3(a,0,-b)

# Surface details follow the loft, including when the parent changes shape.
# Split at its section and ring boundaries. Offset slightly to avoid z-fighting.
static func panel_points(spec: Dictionary,body: Dictionary) -> Array:
	var index := "xyz".find(body.axis)
	if spec.span[0]<body.sections[0][index] or spec.span[1]>body.sections[-1][index]: return []
	var angles := [spec.angles[0]]
	var step := 360.0/(Detail.SIDES if body.get("smooth",false) else SIDES)
	var taper: Array=spec.get("taper",[0,0])
	if spec.has("taper"): step=minf(step,maxf(0.001,(spec.angles[1]-spec.angles[0])/12))
	var next := (floorf(angles[0]/step)+1.0)*step
	while next<spec.angles[1]:
		angles.append(next)
		next+=step
	angles.append(spec.angles[1])
	var points := []
	for i in range(1,body.sections.size()):
		var start: Array=body.sections[i-1]
		var end: Array=body.sections[i]
		var low:=maxf(start[index],spec.span[0])
		var high:=minf(end[index],spec.span[1])
		if high<=low: continue
		var last := []
		var cuts:=angles
		if spec.has("taper"):
			# Add exact intersections at each boundary. Simply clamping
			# the segment ends would leave triangular teeth at the joins.
			cuts=angles.duplicate()
			var mid:=0.5*(float(spec.angles[0])+float(spec.angles[1]))
			cuts.append(mid)
			for j in 2:
				if not taper[j]: continue
				for z in [low,high]:
					var t: float=absf(z-spec.span[j])/taper[j]
					if t>0 and t<1:
						var offset: float=sqrt(t)*(spec.angles[1]-mid)
						cuts.append(mid-offset)
						cuts.append(mid+offset)
			cuts.sort()
		for angle in cuts:
			var a:=on_ring(start,body.axis,deg_to_rad(angle),1.003)
			var b:=on_ring(end,body.axis,deg_to_rad(angle),1.003)
			# Clip longitudinal stripes to a curved leading and trailing
			# edge, splitting at the same stations as the underlying loft.
			var u:=2*inverse_lerp(spec.angles[0],spec.angles[1],angle)-1
			var left:=clampf(spec.span[0]+taper[0]*u*u,low,high)
			var right:=clampf(spec.span[1]-taper[1]*u*u,low,high)
			var p:=a.lerp(b,inverse_lerp(start[index],end[index],left))
			var q:=a.lerp(b,inverse_lerp(start[index],end[index],right))
			var edge := [[p.x,p.y,p.z],[q.x,q.y,q.z]]
			if last and (last[0]!=last[1] or edge[0]!=edge[1]):
				points.append_array([last[0],last[1],edge[1],last[0],edge[1],edge[0]])
			last=edge
	return points

static func loft(spec: Dictionary) -> Mesh:
	var st := SurfaceTool.new()
	var sides := Detail.SIDES if spec.get("smooth",false) else SIDES
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var previous := PackedVector3Array()
	for i in spec.sections.size():
		var section: Array = spec.sections[i]
		var center := vec(section)
		var ring := PackedVector3Array()
		for j in sides:
			ring.append(on_ring(section,spec.axis,j*TAU/sides))
		if previous:
			st.set_smooth_group(0)
			for j in sides:
				var k := (j+1)%sides
				for p in [previous[j],ring[j],ring[k],previous[j],ring[k],previous[k]]:
					st.add_vertex(p)
		if i==0 or i==spec.sections.size()-1:
			# Blend a tiny tip into the adjacent ring. A broad end remains
			# a flat cap with a separate normal, even on an interpolated loft.
			var mid: Array=spec.sections[spec.sections.size()>>1]
			var tip: bool=spec.get("smooth",false) and maxf(section[3],section[4])<0.09*maxf(mid[3],mid[4])
			st.set_smooth_group(0 if tip else -1)
			for j in sides:
				var k := (j+1)%sides
				st.add_vertex(center)
				st.add_vertex(ring[j if i==0 else k])
				st.add_vertex(ring[k if i==0 else j])
		previous=ring
	st.generate_normals()
	st.index()
	return st.commit()

static func surface(spec: Dictionary) -> Mesh:
	var st:=SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	if spec.shape in ["mesh","panel"]:
		for i in range(0,spec.points.size(),3):
			triangle(st,vec(spec.points[i]),vec(spec.points[i+1]),vec(spec.points[i+2]))
	else:
		var points:=line_points(spec)
		var width: float=maxf(0.0001,spec.get("width",0.012))/2.0
		var previous:=PackedVector3Array()
		var side:=Vector3.ZERO
		for i in points.size():
			var p:=points[i]
			var direction:=(points[mini(i+1,points.size()-1)]-points[maxi(i-1,0)]).normalized()
			if direction.is_zero_approx(): continue
			side=side.slide(direction)
			if side.length()<0.001: side=direction.cross(Vector3.UP if absf(direction.y)<0.9 else Vector3.RIGHT)
			side=side.normalized()
			var ring:=PackedVector3Array()
			for j in 6: ring.append(p+side.rotated(direction,j*TAU/6)*width)
			if previous:
				for j in 6:
					var k:=(j+1)%6
					triangle(st,previous[j],ring[j],ring[k])
					triangle(st,ring[k],previous[k],previous[j])
			previous=ring
	return st.commit()

static func mesh(spec: Dictionary) -> Mesh:
	if spec.shape in Detail.PARTS: return Detail.build(spec)
	var size:=vec(spec.get("size",[1,1,1])).abs().max(Vector3.ONE*0.00001)
	var radius:=maxf(0.00001,spec.get("radius",size.x*0.5))
	var height:=maxf(0.00001,spec.get("height",size.y))
	match spec.shape:
		"loft": return loft(spec)
		"box":
			var shape:=BoxMesh.new()
			shape.size=size
			return shape
		"plane":
			var shape:=PlaneMesh.new()
			shape.size=Vector2(size.x,size.z)
			return shape
		"sphere":
			var shape:=SphereMesh.new()
			shape.radius=radius
			shape.height=spec.get("height",radius*2.0)
			shape.radial_segments=96 if radius>0.25 else 20
			shape.rings=48 if radius>0.25 else 10
			return shape
		"cone","cylinder":
			var shape:=CylinderMesh.new()
			shape.top_radius=maxf(0,spec.get("topRadius",0 if spec.shape=="cone" else radius))
			shape.bottom_radius=maxf(0.00001,spec.get("bottomRadius",radius))
			shape.height=height
			shape.radial_segments=36
			shape.rings=1
			return shape
		"capsule":
			var shape:=CapsuleMesh.new()
			shape.radius=radius
			shape.height=maxf(radius*2.0,height)
			shape.radial_segments=20
			return shape
		"torus":
			var shape:=TorusMesh.new()
			shape.outer_radius=radius
			shape.inner_radius=clampf(radius-spec.get("width",radius*0.25),0.000001,radius*0.999)
			shape.rings=40
			shape.ring_segments=12
			return shape
		_:
			return surface(spec)

static func object(spec: Dictionary) -> Node3D:
	if spec.shape=="group": return Node3D.new()
	var color:=Color.from_string(spec.get("color","#988678"),Color.WHITE)
	if spec.shape in ["light","spot"]:
		var light: Light3D
		if spec.shape=="spot":
			var spot:=SpotLight3D.new()
			spot.spot_range=spec.get("range",4.0)
			spot.spot_angle=spec.get("angle",45.0)
			light=spot
		else:
			var fill:=OmniLight3D.new()
			fill.omni_range=spec.get("range",4.0)
			light=fill
		light.light_color=color if spec.has("color") else Color.WHITE
		light.light_energy=spec.get("energy",1.0)
		return light
	if spec.shape=="text":
		var label:=Label3D.new()
		label.modulate=color
		label.outline_size=0
		label.pixel_size=clampf(spec.get("pixelSize",0.003),0.00001,10)
		label.text=spec.get("text",spec.id)
		label.font_size=clampi(spec.get("fontSize",48),8,240)
		if spec.get("billboard",false): label.billboard=BaseMaterial3D.BILLBOARD_ENABLED
		return label
	var instance:=MeshInstance3D.new()
	instance.mesh=mesh(spec)
	var material:=StandardMaterial3D.new()
	if spec.has("texture") and materials().has(spec.texture):
		material.albedo_texture=load(materials()[spec.texture])
		if not spec.has("color"): color=Color.WHITE
		# SphereMesh starts at +Z. Our longitude origin is +Z and the
		# equirectangular texture origin is the opposite meridian.
		if spec.shape=="sphere": material.uv1_offset.x=0.5
	material.albedo_color=Color(color,clampf(spec.get("opacity",color.a),0,1))
	if spec.shape in Detail.PARTS:
		material.vertex_color_use_as_albedo=true
		material.vertex_color_is_srgb=true
		material.albedo_color=Color(1,1,1,material.albedo_color.a)
		material.cull_mode=BaseMaterial3D.CULL_DISABLED
	material.metallic=clampf(spec.get("metallic",0),0,1)
	material.roughness=clampf(spec.get("roughness",0.64),0.02,1)
	if material.albedo_color.a<1: material.transparency=BaseMaterial3D.TRANSPARENCY_ALPHA
	if spec.shape in ["line","mesh","panel","arc","plane"]: material.cull_mode=BaseMaterial3D.CULL_DISABLED
	if spec.get("unlit",spec.shape in ["line","arc"]): material.shading_mode=BaseMaterial3D.SHADING_MODE_UNSHADED
	instance.material_override=material
	return instance
