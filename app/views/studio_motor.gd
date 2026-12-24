extends RefCounted

# A shared point cloud for the empty workspace. Only its sampled positions
# and material weights cross into the animation, just once per process.
static var cloud: MultiMesh
var samples: Array[Color] = []

static func points() -> MultiMesh:
	if cloud: return cloud
	var motor = new()
	motor.build()
	var quad := QuadMesh.new()
	quad.size = Vector2.ONE
	cloud = MultiMesh.new()
	cloud.mesh = quad
	cloud.transform_format = MultiMesh.TRANSFORM_2D
	cloud.use_custom_data = true
	cloud.instance_count = motor.samples.size()
	for i in cloud.instance_count:
		cloud.set_instance_transform_2d(i,Transform2D.IDENTITY)
		cloud.set_instance_custom_data(i,motor.samples[i])
	return cloud

# Custom xyz holds a local position. The last channel packs the rotating
# assembly and its metal so every tab can share the same immutable geometry.
enum { FRAME, GIMBAL, WINDINGS, ROTOR }
var assembly := FRAME

func point(x: float, y: float, z: float, copper:=false):
	samples.append(Color(x,y,z,2*assembly+int(copper)))

func circle(radius: float, z: float, copper: bool, center:=Vector2.ZERO):
	var n:=ceili(TAU*radius/3.05)
	for i in n:
		var a:=TAU*i/n
		point(center.x+radius*cos(a),center.y+radius*sin(a),z,copper)

func rim(radius: int, width: int, depth: int, copper:=false):
	for z in range(-depth,depth+1,3): circle(radius,z,copper)
	for k in range(3,width+1,3):
		circle(radius-k,depth,copper)
		circle(radius-k,-depth,copper)

func barrel(y: float, radius: float, height: int, copper:=false):
	var n:=ceili(TAU*radius/3.)
	for j in range(0,height+1,3):
		for i in n:
			var a:=TAU*i/n
			point(radius*cos(a),y+j,radius*sin(a),copper)

func build():
	rim(193,9,6)
	rim(181,3,3,true)
	for side in [-1,1]:
		barrel(side*188-14,16,28)
		barrel(side*188-6,19,9,true)
	for i in 72:
		var a:=TAU*i/72.
		for r in range(186,192 if i%6 else 198,3):
			point(r*cos(a),r*sin(a),9,true)
	assembly=GIMBAL
	rim(161,8,6,true)
	rim(151,3,3)
	for i in 12:
		circle(4,9,false,Vector2.from_angle(TAU*i/12.)*157)
	assembly=WINDINGS
	rim(132,6,6)
	rim(91,4,6)
	for j in 12:
		var a:=TAU*j/12.
		for k in 12:
			var b:=a+.051+k*.038
			for i in 36:
				var v:=TAU*i/36.
				var r:=111.+19.*cos(v)
				point(r*cos(b),r*sin(b),19*sin(v),k>0 and k<11)
		for k in range(-4,5,2):
			for r in range(60,132,3):
				var pos:=Vector2(r,k).rotated(a)
				point(pos.x,pos.y,0)
	assembly=ROTOR
	barrel(-107,10,213)
	for side in [-1,1]:
		barrel(side*80-5,20,12,true)
		barrel(side*63-7,32,15)
	for j in 16:
		for i in range(-54,55,3):
			var a:=TAU*j/16.+i*.009
			for k in 4:
				var r:=40.+15.*cos(i/47.)-k*4
				point(r*cos(a),i,r*sin(a),j%2==1)
