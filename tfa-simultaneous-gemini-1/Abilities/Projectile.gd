class_name Projectile
extends CharacterBody2D

## Unified physics-based projectile.
##
## Per-frame swept movement via move_and_collide. On first contact with anything
## on PROJECTILE_HIT_MASK (structures + characters), emits `hit(collision)` and
## frees itself. If the projectile travels `max_range` or lives for
## `max_lifetime`, it emits `expired(final_position)` and frees itself.
##
## The visual is the caller's responsibility — instantiate this script (no scene
## file needed), add your sprite as a child, then call `launch()`. The script
## adds its own CollisionShape2D in _ready unless one is already present, so
## callers that want a custom shape (e.g. a capsule for arrows) can add it
## before the node enters the tree.
##
## Pause integrity: physics step is gated on PauseManager.is_paused so a paused
## game does not advance the projectile.

signal hit(collision: KinematicCollision2D)
signal expired(final_position: Vector2)

@export var speed: float = 1200.0
@export var max_range: float = 900.0
@export var max_lifetime: float = 5.0
@export var collision_radius: float = 4.0
@export var spin_rate: float = 0.0  # rad/s; non-zero to override direction-aligned rotation each frame

var direction: Vector2 = Vector2.RIGHT
var distance_traveled: float = 0.0
var elapsed: float = 0.0
var _launched: bool = false


func _ready() -> void:
	collision_layer = CollisionLayers.PROJECTILES
	collision_mask = CollisionLayers.PROJECTILE_HIT_MASK
	if not _has_collision_shape():
		var cs := CollisionShape2D.new()
		var circle := CircleShape2D.new()
		circle.radius = collision_radius
		cs.shape = circle
		add_child(cs)


## Position the projectile and start moving in `dir`. `shooter` is added as a
## collision exception so the projectile does not impact the firer's own body
## on its first step. Call after the projectile is in the scene tree.
func launch(from_pos: Vector2, dir: Vector2, shooter: CollisionObject2D = null) -> void:
	global_position = from_pos
	direction = dir.normalized()
	rotation = direction.angle()
	if shooter != null:
		add_collision_exception_with(shooter)
	_launched = true

## A weapon shot from a muzzle that may lie well ahead of the shooter's body (the rig2
## arm: a pistol's muzzle is 50-84 px ahead of the body centre, past a body or a thin
## wall the shooter is pressed against). The shot still leaves from `muzzle` along
## `dir`, but the way the arm reaches, from `centre` (the shooter's body centre) out to
## the muzzle, is swept first: whatever stands there is hit at once, with the same `hit`
## signal a hit in flight gives. Nothing there: the projectile is at `muzzle`, exactly
## as after launch(). Call after the projectile is in the scene tree.
##
## Characters do not block each other, so another body may cover `centre` itself (an
## ally shoulder to shoulder or right behind, a deck walker above someone on the
## ground). Such a body is in the way of the arm only if it stands AHEAD at the
## shooter's own height: one that is beside or behind (not more ahead along `dir` than
## it is to the side), or at another elevation (SWEEP_ELEVATION_GAP, the rule
## ProceduralCharacter.get_separation_vector uses), is left out of the sweep, and is
## an ordinary target again once the shot is in flight.
const SWEEP_ELEVATION_GAP: float = 0.5


func launch_swept(muzzle: Vector2, dir: Vector2, shooter: CollisionObject2D, centre: Vector2) -> void:
	launch(muzzle, dir, shooter)
	var reach: Vector2 = muzzle - centre
	if reach.length_squared() <= 0.0001:
		return
	global_position = centre
	var skipped: Array[PhysicsBody2D] = _bodies_not_ahead(centre, shooter)
	for body: PhysicsBody2D in skipped:
		add_collision_exception_with(body)
	var collision: KinematicCollision2D = move_and_collide(reach)
	if collision != null:
		_launched = false
		hit.emit(collision)
		queue_free()
		return
	for body: PhysicsBody2D in skipped:
		remove_collision_exception_with(body)
	global_position = muzzle


## The character bodies that cover `centre` (this projectile's shape laid there) without
## standing ahead of it along `direction` at the shooter's elevation: see launch_swept.
func _bodies_not_ahead(centre: Vector2, shooter: CollisionObject2D) -> Array[PhysicsBody2D]:
	var out: Array[PhysicsBody2D] = []
	var cs: CollisionShape2D = null
	for child: Node in get_children():
		if child is CollisionShape2D:
			cs = child
			break
	if cs == null or cs.shape == null:
		return out
	var query: PhysicsShapeQueryParameters2D = PhysicsShapeQueryParameters2D.new()
	query.shape = cs.shape
	query.transform = Transform2D(rotation, centre) * cs.transform
	query.collision_mask = CollisionLayers.CHARACTERS
	query.collide_with_bodies = true
	query.collide_with_areas = false
	var exclude: Array[RID] = [get_rid()]
	if shooter != null:
		exclude.append(shooter.get_rid())
	query.exclude = exclude
	var shooter_elev: Variant = shooter.get(&"current_elevation") if shooter != null else null
	for row: Dictionary in get_world_2d().direct_space_state.intersect_shape(query, 16):
		var body: PhysicsBody2D = row.get("collider") as PhysicsBody2D
		if body == null:
			continue
		var to: Vector2 = body.global_position - centre
		var ahead: float = to.dot(direction)
		var beside: float = absf(to.cross(direction))
		var skip: bool = ahead <= 0.0 or ahead < beside
		var elev: Variant = body.get(&"current_elevation")
		if not skip and shooter_elev != null and elev != null \
				and absf(float(elev) - float(shooter_elev)) > SWEEP_ELEVATION_GAP:
			skip = true
		if skip:
			out.append(body)
	return out


func _physics_process(delta: float) -> void:
	if PauseManager.is_paused or not _launched:
		return
	elapsed += delta
	if elapsed >= max_lifetime:
		_expire()
		return
	var step := direction * speed * delta
	var collision := move_and_collide(step)
	if collision != null:
		hit.emit(collision)
		queue_free()
		return
	distance_traveled += step.length()
	if spin_rate != 0.0:
		rotation += spin_rate * delta
	# TODO(future): max_range is checked AFTER moving, so an unblocked projectile
	# overshoots its target by up to one physics step (~7 px for the 400 px/s
	# ability default at 60 Hz, ~30 px for an 1800 px/s pistol). Clamp the final
	# step to land exactly at max_range when precision matters.
	if distance_traveled >= max_range:
		_expire()


func _expire() -> void:
	expired.emit(global_position)
	queue_free()


func _has_collision_shape() -> bool:
	for child in get_children():
		if child is CollisionShape2D:
			return true
	return false
