extends RefCounted

# Parametric parts for vehicles and machinery. No asset lookup, executable
# input or model-specific dimensions. Positions are local to the node.
const PARTS := ["turbofan","wheel","airfoil","cabin","windscreen"]
const FITTED := ["cabin","windscreen"]
const SIDES := 64
var surface := SurfaceTool.new()

static func detailed(view: Dictionary) -> bool:
	return view.get("nodes",[]).any(func(n):return n.get("shape") in PARTS or n.get("smooth",false))

static func build(spec: Dictionary) -> Mesh:
	var builder = new()
	builder.surface.begin(Mesh.PRIMITIVE_TRIANGLES)
	match spec.shape:
		"turbofan": builder.turbofan(spec)
		"wheel": builder.wheel(spec)
		"airfoil": builder.airfoil(spec)
		"cabin": builder.cabin(spec)
		"windscreen": builder.windscreen(spec)
	builder.surface.index()
	return builder.surface.commit()

# Shape-preserving cubic interpolation in station space. A constant barrel
# stays constant. At a maximum the two sides meet with zero slope.
static func slope(a: Array, b: Array, c: Array, axis: int, component: int) -> float:
	var h: float = b[axis]-a[axis]
	var k: float = c[axis]-b[axis]
	var left: float = (b[component]-a[component])/h
	var right: float = (c[component]-b[component])/k
	if left*right<=0: return 0
	return 3*(h+k)/((2*k+h)/left+(2*h+k)/right)

static func smooth(sections: Array,axis: int) -> Array:
	var result := []
	for i in range(1,sections.size()):
		var a: Array = sections[i-1]
		var b: Array = sections[i]
		var length: float = b[axis]-a[axis]
		var start := []
		var end := []
		for j in 5:
			var delta: float = b[j]-a[j]
			start.append(delta if i==1 else slope(sections[i-2],a,b,axis,j)*length)
			end.append(delta if i+1==sections.size() else slope(a,b,sections[i+1],axis,j)*length)
		result.append(a)
		for j in range(1,4):
			var t := j/4.0
			var sample := []
			for k in 5:
				sample.append(lerpf(a[k],b[k],t*t*(3-2*t))+t*(1-t)*((1-t)*start[k]-t*end[k]))
			result.append(sample)
	result.append(sections[-1])
	return result

func vertex(p: Vector3, normal: Vector3, tint: Color):
	surface.set_normal(normal)
	surface.set_color(tint)
	surface.add_vertex(p)

func quad(a: Vector3,b: Vector3,c: Vector3,d: Vector3,tint: Color,na: Vector3,nb: Vector3,nc: Vector3,nd: Vector3):
	if (c-a).cross(b-d).dot(na+nb+nc+nd)<0:
		vertex(a,na,tint)
		vertex(d,nd,tint)
		vertex(c,nc,tint)
		vertex(a,na,tint)
		vertex(c,nc,tint)
		vertex(b,nb,tint)
		return
	vertex(a,na,tint)
	vertex(b,nb,tint)
	vertex(c,nc,tint)
	vertex(a,na,tint)
	vertex(c,nc,tint)
	vertex(d,nd,tint)

func flat(a: Vector3,b: Vector3,c: Vector3,d: Vector3,tint: Color,up: Vector3):
	var normal := (b-a).cross(d-a).normalized()
	if normal.is_zero_approx(): normal=up
	if normal.dot(up)<0: normal=-normal
	quad(a,b,c,d,tint,normal,normal,normal,normal)

# Surface of revolution about +Z, or +X for wheels. Each pair [z,r]
# defines a station. Profile order follows the outside from rear to front,
# then continues back inside the bore. Normals roll around the inlet lip.
func lathe(profile: Array,tint: Color,axle:=false):
	var count := 40 if axle else 64
	for i in range(1,profile.size()):
		var a: Array = profile[i-1]
		var b: Array = profile[i]
		var color: Color = a[2] if a.size()>2 else tint
		var normal := Vector2(b[0]-a[0],a[1]-b[1]).normalized()
		var first := normal
		var second := normal
		if i>1:
			var prev: Array = profile[i-2]
			var left := Vector2(a[0]-prev[0],prev[1]-a[1]).normalized()
			if left.dot(normal)>0.38: first=(left+normal).normalized()
		if i+1<profile.size():
			var following: Array = profile[i+1]
			var right := Vector2(following[0]-b[0],b[1]-following[1]).normalized()
			if right.dot(normal)>0.38: second=(right+normal).normalized()
		var axis := Vector3.RIGHT if axle else Vector3.BACK
		var u := Vector3.BACK if axle else Vector3.RIGHT
		var p := u
		for j in range(1,count+1):
			var q := u*cos(j*TAU/count)+Vector3.UP*sin(j*TAU/count)
			var x := p*first.x+axis*first.y
			var y := q*first.x+axis*first.y
			var z := p*second.x+axis*second.y
			var w := q*second.x+axis*second.y
			quad(axis*a[0]+p*a[1],axis*a[0]+q*a[1],axis*b[0]+q*b[1],axis*b[0]+p*b[1],color,x,y,w,z)
			p=q

func wheel(spec: Dictionary):
	var r: float = spec.radius
	var w: float = spec.width*0.5
	var silver:=Color("#b1b8c1")
	var tire:=Color.from_string(spec.get("color","#252934"),Color("#252934"))
	lathe([[-w*0.8,0],[-w*0.8,r*0.38],[-w,r*0.43],[-w,r*0.47,tire],
		[-w*1.04,r*0.77],[-w*0.93,r*0.92],[-w*0.65,r*0.99],[0,r],
		[w*0.65,r*0.99],[w*0.93,r*0.92],[w*1.04,r*0.77],[w,r*0.47,silver],
		[w,r*0.43,silver],[w*0.8,r*0.38,Color("#767e8c")],[w*0.8,0]],tire,true)
	lathe([[-w*1.1,0],[-w*1.1,r*0.17],[-w*0.75,r*0.22],
		[w*0.75,r*0.22],[w*1.1,r*0.17],[w*1.1,0]],silver,true)
	for side in [-1.0,1.0]:
		for i in 10:
			var ctr := Vector3(w*0.86*side,sin(i*TAU/10)*r*0.315,cos(i*TAU/10)*r*0.315)
			var h := Vector3.UP*r*0.049
			var v := Vector3.BACK*r*0.049
			flat(ctr-h-v,ctr+h-v,ctr+h+v,ctr-h+v,Color("#363d49"),Vector3.RIGHT*side)

func turbofan(spec: Dictionary):
	var r: float = spec.radius
	var d: float = spec.depth
	var blades := int(spec.get("count",22))
	var body := Color.from_string(spec.get("color","#ecf0f5"),Color.WHITE)
	var metal := Color("#b4c1ce")
	var dull := Color("#758293")
	var core := Color("#414654")
	var dark := Color("#121724")
	var rim := Color("#d9e0e9")
	# Outer fan cowl, lip and shadowed inlet. Leave the center genuinely open.
	lathe([[-0.266*d,0.79*r,dull],[-0.275*d,0.833*r,metal],[-0.25*d,0.851*r],
		[-0.091*d,0.946*r],[-0.08*d,0.951*r,body.darkened(0.13)],[-0.075*d,0.953*r],
		[0.13*d,r],[0.275*d,0.993*r],[0.385*d,0.97*r,metal],[0.45*d,0.946*r,rim],
		[0.485*d,0.921*r,rim],[0.5*d,0.872*r,metal],[0.49*d,0.824*r,dull],
		[0.456*d,0.79*r,core],[0.40*d,0.768*r,Color("#333b48")],
		[0.33*d,0.762*r,dark],[0.296*d,0.755*r,dark],[0.296*d,0]],body)
	# Staggered exhaust cones and the annular bypass outlet.
	lathe([[-0.5*d,0],[-0.48*d,0.10*r],[-0.402*d,0.227*r],[-0.362*d,0.25*r],
		[-0.362*d,0.37*r,metal],[-0.423*d,0.399*r,dull],[-0.418*d,0.42*r,metal],
		[-0.277*d,0.54*r,core],[-0.157*d,0.62*r,dark],[-0.157*d,0.86*r,dull],[-0.266*d,0.79*r]],core)
	# Sweep the vanes from the hub and twist their chords. A narrow bright
	# leading edge keeps each blade readable inside the shadowed bore.
	for i in blades:
		var theta:=i*TAU/blades
		var prev: Array[Vector3]=[]
		var steps:=[0.0,0.065,0.38,0.72,1.0]
		for j in 10:
			var t:=j/9.0
			var angle:=theta-0.27*t+0.54*t*t
			var reach:=lerpf(0.16,0.763,t)*r
			var row: Array[Vector3]=[]
			for k in steps.size():
				var u: float=steps[k]
				var a: float=angle+TAU/blades*(u-0.5)*(1.28-0.30*t)
				var z: float=0.354+0.008*t-(0.048-0.024*t)*u+0.017*sin(PI*u)
				row.append(Vector3(cos(a)*reach,sin(a)*reach,d*z))
				if not j or not k: continue
				var tint:=Color("#9aa5b3") if k==1 else Color("#647181").darkened((k-2)*0.22)
				flat(prev[k-1],prev[k],row[k],row[k-1],tint,Vector3.BACK)
			prev=row
	lathe([[0.29*d,0.19*r],[0.348*d,0.18*r],[0.39*d,0.134*r],[0.412*d,0.085*r],[0.422*d,0]],Color("#252c36"))
	for i in 30:
		var pts := []
		for j in [i,i+1]:
			var t: float = j/30.0
			for off in [-0.012,0.012]:
				var radius: float = maxf(0.001,0.17*t+off)
				pts.append(Vector3(r*radius*cos(t*7.7),r*radius*sin(t*7.7),d*(0.426-1.9*radius*radius)))
		flat(pts[0],pts[1],pts[3],pts[2],rim,Vector3.BACK)

# A chord runs from the rounded +Z leading edge to the thin -Z trailing edge.
static func foil_point(s: Array,u: float,side: float,vertical: bool) -> Vector3:
	var cross := 5*(0.2969*sqrt(u)-0.126*u-0.3516*u*u+0.2843*u*u*u-0.1015*u*u*u*u)
	var camber := 0.0 if vertical else 0.25*u*(1-u)
	var h: float = (cross*side+camber)*s[3]
	var p := Vector3(s[0],s[1],s[2]+(0.5-u)*s[4])
	if vertical: p.x+=h
	else: p.y+=h
	return p

# Give both sides of each swept strip smooth chordwise lighting. Leave a
# crease at station changes (wing kinks, the start of a winglet, etc.).
static func foil_normal(s: Array,u: float,side: float,vertical: bool,span: Vector3) -> Vector3:
	var tangent:=foil_point(s,minf(1,u+0.0001),side,vertical)-foil_point(s,maxf(0,u-0.0001),side,vertical)
	var n:=span.cross(tangent).normalized()
	return n*side*(-1 if vertical else 1)

func airfoil(spec: Dictionary):
	var base := Color.from_string(spec.get("color","#d6dce6"),Color.WHITE)
	var vertical: bool = spec.axis=="y"
	var seams: bool=spec.get("seams",true)
	var axis:=1 if vertical else 0
	var start: float=spec.sections[0][axis]
	var length: float=spec.sections[-1][axis]-start
	var panels:=int(spec.get("count",1 if vertical else 5))
	var samples := [0.0,0.001,0.004,0.01,0.025,0.055,0.086,0.116,0.122,0.17,0.23,0.31,0.43,0.51,0.56,0.565,0.61,0.70,0.73,0.74,0.83,0.90,0.985,1.0]
	for i in range(1,spec.sections.size()):
		var a: Array=spec.sections[i-1]
		var b: Array=spec.sections[i]
		for j in range(1,samples.size()):
			var u: float=samples[j-1]
			var v: float=samples[j]
			# Slats, spoilers and trailing surfaces have separate joints.
			var tint:=base
			if seams:
				if not vertical and u<0.116: tint=base.lerp(Color("#8693a4"),0.52)
				if not vertical and u>=0.122 and u<0.56: tint=base.darkened(0.09)
				if (u==0.116 and not vertical) or u==0.73: tint=base.darkened(0.52)
				if u>=0.74: tint=base.lightened(0.095)
			for side in [-1.0,1.0]:
				var p:=foil_point(a,u,side,vertical)
				var q:=foil_point(a,v,side,vertical)
				var x:=foil_point(b,u,side,vertical)
				var y:=foil_point(b,v,side,vertical)
				var np:=foil_normal(a,u,side,vertical,x-p)
				var nq:=foil_normal(a,v,side,vertical,y-q)
				var nx:=foil_normal(b,u,side,vertical,x-p)
				var ny:=foil_normal(b,v,side,vertical,y-q)
				var spoiler: bool=not vertical and side>0 and u>=0.56 and u<0.73
				var shade:=base.darkened(0.46) if seams and spoiler and u==0.56 else tint
				if seams and (spoiler or u>=0.74 or (not vertical and u<0.116)):
					var from:=0.0
					var divisions:=panels if u<0.74 else maxi(1,ceili(panels*0.5))
					for k in range(1,divisions):
						var joint:=start+length*k/divisions
						if joint<a[axis] or joint>=b[axis]: continue
						var t:=inverse_lerp(a[axis],b[axis],joint)
						var end:=minf(1,t+0.006*a[4]/maxf(0.001,p.distance_to(x)))
						if t>from:
							quad(p.lerp(x,from),q.lerp(y,from),q.lerp(y,t),p.lerp(x,t),shade,np,nq,ny,nx)
						quad(p.lerp(x,t),q.lerp(y,t),q.lerp(y,end),p.lerp(x,end),base.darkened(0.48),np,nq,ny,nx)
						from=end
					p=p.lerp(x,from)
					q=q.lerp(y,from)
				quad(p,q,y,x,shade,np,nq,ny,nx)
			for end in [0,1]:
				if (end==0 and i>1) or (end==1 and i<spec.sections.size()-1): continue
				var profile: Array = a if end==0 else b
				var up := Vector3.UP if vertical else Vector3.RIGHT
				flat(foil_point(profile,u,-1,vertical),foil_point(profile,u,1,vertical),
					foil_point(profile,v,1,vertical),foil_point(profile,v,-1,vertical),base,up if end else -up)

# Sample a Z loft at a station. The two sides share the cross-section,
# including any changes in center height, breadth and curvature.
var body := []
var radius := 1.0
var belt := 0.0
var shell_color := Color.WHITE
var glass_color := Color("#192b40")

func skin(spec: Dictionary):
	body=spec.sections
	var widest: Array=body[0]
	for section in body:
		if section[3]>widest[3]: widest=section
	radius=widest[3]*0.5
	belt=widest[1]+spec.get("belt",radius*0.29)
	shell_color=Color.from_string(spec.shell_color,Color.WHITE)
	glass_color=Color.from_string(spec.get("color","#1b2b3e"),Color("#1b2b3e"))

func section_at(z: float) -> Vector4:
	var lo:=0
	var hi:=body.size()-1
	while hi-lo>1:
		var mid: int=(hi+lo)>>1
		if z<body[mid][2]: hi=mid
		else: lo=mid
	var a: Array=body[lo]
	var b: Array=body[hi]
	var t:=clampf(inverse_lerp(a[2],b[2],z),0,1)
	return Vector4(lerpf(a[0],b[0],t),lerpf(a[1],b[1],t),lerpf(a[3],b[3],t)*0.5,lerpf(a[4],b[4],t)*0.5)

func skin_point(z: float,y: float,side: float,layer: float) -> Vector3:
	var s:=section_at(z)
	var v:=clampf((y-s.y)/s.w,-0.999999,0.999999)
	var u:=sqrt(maxf(0,1-v*v))
	return Vector3(s.x+s.z*side*u*(1+layer),s.y+s.w*v*(1+layer),z)

# Use horizontal slices, so the door outline follows the side of the barrel.
func inset(side: float,z: float,y: float,w: float,h: float,rounding: float,color: Color,layer: float):
	var samples:=12 if h>0.35*radius else 6
	var prev1:=Vector3.ZERO
	var prev2:=Vector3.ZERO
	var corner:=minf(w,h)*rounding*0.5
	for i in range(samples+1):
		var v: float=-cos(i*PI/samples)*0.5*h
		var t:=maxf(0,absf(v)+corner-h*0.5)
		var half:=w*0.5-corner+sqrt(maxf(0,corner*corner-t*t))
		var lo:=skin_point(z-half,y+v,side,layer)
		var hi:=skin_point(z+half,y+v,side,layer)
		if i: flat(prev1,prev2,hi,lo,color,Vector3.RIGHT*side)
		prev1=lo
		prev2=hi

# Three stepped rings around each pane. The outer metal lip stands proud of
# the seal. Its inner edge falls away toward the shaded face of the window.
func port(side: float,z: float,y: float,w: float,h: float,layer: float):
	var previous: Array[Vector3]=[]
	var normal:=Vector3.RIGHT*side
	var center:=skin_point(z,y,side,layer+0.001)
	const TINTS:=[Color("#87919b"),Color("#c2cbd4"),Color("#324052")]
	for i in 21:
		var u:=cos(TAU*i/20)
		var v:=sin(TAU*i/20)
		var dz:=0.5*w*signf(u)*pow(absf(u),0.83)
		var dy:=0.5*h*signf(v)*pow(absf(v),0.78)
		var rim: Array[Vector3]=[]
		for step in [[1.14,0.0],[1.09,0.005],[1.035,0.005],[0.97,0.001]]:
			rim.append(skin_point(z+dz*step[0],y+dy*step[0],side,layer+step[1]))
		if i:
			for k in 3: flat(previous[k],previous[k+1],rim[k+1],rim[k],TINTS[k],normal)
			var tint:=glass_color.lerp(Color("#8197ad"),0.11)
			var pts: Array[Vector3]=[center,rim[-1],previous[-1]]
			if (pts[2]-center).cross(pts[1]-center).dot(normal)<0: pts.reverse()
			for p in pts:
				vertex(p,normal,tint.lerp(Color("#a7bfce"),clampf((p.y-y)/h,0,0.5)*0.55))
		previous=rim

func cabin(spec: Dictionary):
	skin(spec)
	var w: float=spec.get("width",radius*0.15)
	var h: float=spec.get("height",radius*0.205)
	var count:=int(spec.count)
	var doors: Array=spec.get("doors",[])
	var exits: Array=spec.get("exits",[])
	for side in [-1.0,1.0]:
		for i in count:
			var z:=lerpf(spec.span[0],spec.span[1],i/float(maxi(1,count-1)))
			if doors.any(func(d):return absf(d-z)<0.34*radius) or exits.any(func(d):return absf(d-z)<0.26*radius): continue
			port(side,z,belt,w,h,0.005)
		for z in doors+exits:
			var full: bool=z in doors
			var dw:=radius*(0.435 if full else 0.305)
			var dh:=radius*(0.98 if full else 0.59)
			var y:=belt-radius*(0.115 if full else 0.08)
			inset(side,z,y,dw,dh,0.34,Color("#566171"),0.006)
			inset(side,z,y,dw-radius*0.035,dh-radius*0.035,0.34,shell_color,0.010)
			port(side,z,belt,w*0.75,h*0.73,0.014)
			inset(side,z+dw*0.20,belt-dh*0.24,dw*0.31,dh*0.050,0.80,Color("#646e7c"),0.015)
			inset(side,z+dw*0.22,belt-dh*0.24,dw*0.23,dh*0.022,0.65,Color("#bdc8d2"),0.018)
			inset(side,z+dw*0.38,belt-dh*0.24,dw*0.035,dh*0.038,0.82,Color("#be3d32"),0.019)
			if full: inset(side,z,y-dh*0.44,dw*0.91,dh*0.037,0.1,Color("#9da8b4"),0.015)

# Intersect a horizontal cut with the crown to locate the center post of
# a wraparound windscreen. A steep or blunt nose produces a different rake.
func crown(y: float) -> float:
	for i in range(body.size()-1,0,-1):
		var a: Array=body[i-1]
		var b: Array=body[i]
		var from: float=a[1]+0.5*a[4]
		var to: float=b[1]+0.5*b[4]
		if from>=y and to<y: return lerpf(a[2],b[2],inverse_lerp(from,to,y))
	return body[-1][2]

# Project the pane footprint back onto the interpolated skin along its
# normal. A single normal on the glass preserves the flat reflection while
# the sill, seal and corners remain flush with the body at every section.
func fitted(point: Vector3,n: Vector3,layer: float) -> Vector3:
	var lo:=-0.28*radius
	var hi:=0.28*radius
	for i in 11:
		var mid:=(lo+hi)*0.5
		var p:=point+n*mid
		var section:=section_at(p.z)
		var x:=(p.x-section.x)/section.z
		var y:=(p.y-section.y)/section.w
		if x*x+y*y>1 or p.z>body[-1][2]: hi=mid
		else: lo=mid
	return point+n*(hi+radius*layer)

func glazing_plane(grid: Array,side: float,pane: int):
	var a: Vector3=grid[0][0]
	var b: Vector3=grid[0][-1]
	var c: Vector3=grid[-1][-1]
	var d: Vector3=grid[-1][0]
	var n:=(c-a).cross(d-b).normalized()
	if n.dot(Vector3(side,0.75,1.0-pane*0.4))<0: n=-n
	var pts: Array[Vector3]=[a,b,c]
	if pane==2:
		pts[2]=b.lerp(c,0.76)
		pts.append(c.lerp(d,0.165))
	pts.append(d)
	var center: Vector3=(a+b+c+d)*0.25
	var outer:=Color("#a0afbe")
	var seal:=Color("#28303b")
	var sky:=Color("#8eabc0")
	var rings:=[1.0,0.944,0.895,0.68,0.46,0.23,0.0]
	for j in pts.size():
		var prev: Array[Vector3]=[]
		var p:=pts[j]
		var q:=pts[(j+1)%pts.size()]
		for i in 11:
			var edge:=p.lerp(q,i/10.0)
			var row: Array[Vector3]=[]
			for k in rings.size():
				var layer:=0.004 if k!=1 else 0.010
				var v:=fitted(center.lerp(edge,rings[k]),n,layer)
				row.append(v)
				if not i or not k: continue
				var color:=glass_color.lerp(sky,clampf(0.15+0.5*(v.y-center.y)/radius,0.03,0.29)+pane*0.03)
				if k==1: color=outer
				if k==2: color=seal
				quad(prev[k-1],prev[k],row[k],row[k-1],color,n,n,n,n)
			prev=row

func windscreen(spec: Dictionary):
	skin(spec)
	var h: float=spec.get("height",radius*0.275)
	var length: float=spec.get("depth",radius*0.97)
	var base := belt-h*0.40
	var aft := crown(base)-length
	# Place the rake changes at the posts and chamfer the upper aft corner.
	for side in [-1.0,1.0]:
		for pane in 3:
			var grid:=[]
			for v: float in [0.0,1.0]:
				var y0 := base+h*v*0.89
				var first := lerpf(crown(base)-0.27*length,crown(base+h*0.89)-0.19*length,v)
				var last := aft+length*0.325
				var tip := aft+length*0.021*v
				var row := []
				for u: float in [0.038,0.962]:
					var z: float
					var y: float
					if pane==0:
						y=y0+u*u*h*(0.12-0.06*v)
						z=lerpf(crown(y),first,u*u)
					else:
						z=lerpf(first,last,u) if pane==1 else lerpf(last,tip,u)
						y=y0+h*lerpf(0.12-0.06*v,-0.14+0.20*v,u if pane==1 else 1.0)
					row.append(skin_point(z,y,side,0))
				grid.append(row)
			glazing_plane(grid,side,pane)
	if not spec.get("seams",true): return
	# A narrow circumferential joint ahead of the glazing.
	var front: float=body[-1][2]
	var seam:=lerpf(front,crown(base),0.78)
	for i in SIDES:
		var pts:=[]
		for z in [seam,seam+radius*0.008]:
			var s:=section_at(z)
			for j in [i,i+1]:
				var a: float=j*TAU/SIDES
				pts.append(Vector3(s.x+cos(a)*s.z*1.004,s.y+sin(a)*s.w*1.004,z))
		flat(pts[0],pts[1],pts[3],pts[2],shell_color.darkened(0.24),Vector3.BACK)

const GUIDE := """
For a realistic model, work like a scale modeler. Read the geometry and placement from reference figures, down to the local curves, seams, apertures, supports, and repeated details that identify this exact design. No primitive placeholders, flat painted substitutes, text, or unrelated decorations. Preserve intentional stylization when requested.
These editable primitives help with vehicles and machinery. Orient aircraft facing +Z. Put the forward end at the HIGHEST Z. Measure all stations from the same origin. All fields are local coordinates. No baked-in aircraft dimensions.
- Add smooth:true to a loft to interpolate its cross sections smoothly. Describe a curved nose with many close, nonuniform stations at the tip and brow. Use the outline from both side and top drawings. A rounded radome fattens quickly from its tiny endpoint, then blends smoothly into the barrel. Use the measured underside and roof at EACH station to compute the vertical center and height. Use the actual rear-body upsweep and tail thickness. Avoid long straight cones and bumps.
- shape "windscreen", parent the id of a smooth Z loft, fits six divided angled front/side panes to the +Z nose. shape "cabin" with the same parent fits individual framed windows on both sides. Both automatically fit that parent's sections. Omit position, rotation and scale on both. Optional belt is vertical distance ABOVE barrel center, defaults to 0.29 times barrel radius. Optional height is the glass height, color is glass color. On windscreen depth sets the longitudinal extent. Defaults fit typical glazing. Cabin requires span:[lowestZ,highestZ] of window centers, count (1–90 window stations per side before exclusions), doors:[Z stations] and exits:[Z stations]. Use both full doors and overwing exits as shown, not a painted stripe. Windows that intersect openings are skipped automatically. Optional width is one window's width. For a painted stripe use panel with taper:[startLength,endLength] to round off each end, in local units along the axis. Keep clear of glazing. Taper a belly stripe over several body radii.
- shape "airfoil" with axis "x" for wings or horizontal tail, "y" for fins or upturned tips, uses the same ordered sections as a loft. First diameter is thickness and second full chord along Z, centered at each section Z. Includes a rounded +Z leading edge, camber, tapered trailing edge, slats, spoilers and control seams. Optional count is the number of panel divisions along the span (1–12, default 5 for horizontal and 1 for vertical). Use fewer for small stabilizers. Specify the root, kink, tip and any intermediate stations. Match the drawing at both leading AND trailing edges. Seat roots well inside their parent volumes. Model the underside flap track fairings separately, nestled into the wing, extending aft.
- shape "turbofan", position at the whole engine center, radius is outer nacelle radius, depth is entire length. Faces +Z and includes inlet, lip, blades, spinner, fan cowl and exhaust. Optional count 6–48 blades, color paints the nacelle. The inlet is at centerZ + depth/2. No additional fan disks or rings. Mount with a swept streamlined loft pylon reaching INTO the wing and nacelle, never through the top.
- shape "wheel" includes tire and rim with axle along X. Use position at the hub, radius and width. Do not rotate for X axles. Connect paired wheels with an axle and realistic supported struts and doors. Match the ground contact exactly on all tires.
Use these shapes where appropriate and build secondary details such as fairings and gear braces. Aim for a finely finished presentation at close range with a cohesive restrained paint scheme, contrasting glazing and realistic metal accents. Use realistic metallic finishes, a contrasting tail and cowl accents. No abrupt stripe cutoff on the nose. Add the visible antennae, navigation lamps, gear bays and tapered strut covers where the drawing calls for them. For a grounded vehicle use one seamless matte ground plane at tire level for contact shadows. Extend it at least twenty times the subject length in X and Z, roughness 0.95 and a muted slate contrasting with the vehicle. Aim for a front three-quarter view, 25–38 degrees off the nose, pitch 16–22, fov 27–33, with room for both wingtips and at least 6% margin. Choose a distance of about 1.4 times subject length at these settings. Refine scale and structure first.
"""
