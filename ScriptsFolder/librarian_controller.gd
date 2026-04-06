extends CharacterBody3D

# ─────────────────────────────────────────
#  THE LAST LIBRARIAN — Character Controller
#  Third Person | Godot 4.x
# ─────────────────────────────────────────

# === MOVEMENT ===
@export_group("Movement")
@export var walk_speed: float = 5.0
@export var sprint_speed: float = 9.0
@export var acceleration: float = 12.0
@export var friction: float = 16.0
@export var air_friction: float = 3.0
@export var jump_force: float = 6.0
@export var gravity: float = 20.0
@export var jump_buffer_time: float = 0.15
@export var coyote_time: float = 0.12

# === CAMERA ===
@export_group("Camera")
@export var mouse_sensitivity: float = 0.25
@export var min_pitch: float = -60.0
@export var max_pitch: float = 70.0
@export var camera_distance: float = 4.5
@export var camera_height: float = 1.6
@export var camera_smoothing: float = 10.0
@export var camera_collision_margin: float = 0.3

# === CARRYING (books) ===
@export_group("Carry")
@export var grab_range: float = 2.5
@export var carry_height: float = 1.2
@export var carry_distance: float = 1.8
@export var carry_smoothing: float = 15.0
@export var throw_force: float = 12.0

# ─── Node refs (assign in Inspector or keep as-is if named correctly) ───
@onready var camera_pivot: Node3D = $CameraPivot
@onready var camera: Camera3D = $CameraPivot/SpringArm3D/Camera3D
@onready var spring_arm: SpringArm3D = $CameraPivot/SpringArm3D
@onready var mesh: Node3D = $MeshInstance3D
@onready var animation_player: AnimationPlayer = $AnimationPlayer if has_node("AnimationPlayer") else null
@onready var interact_ray: RayCast3D = $CameraPivot/SpringArm3D/Camera3D/InteractRay

# ─── Internal state ───
var _yaw: float = 0.0
var _pitch: float = 0.0
var _jump_buffer: float = 0.0
var _coyote_timer: float = 0.0
var _was_on_floor: bool = false
var _is_sprinting: bool = false
var _carried_object: RigidBody3D = null
var _carry_target: Vector3 = Vector3.ZERO
var _current_speed: float = 0.0

# ─────────────────────────────────────────
func _ready() -> void:
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
	spring_arm.spring_length = camera_distance
	spring_arm.position.y = camera_height

# ─────────────────────────────────────────
func _unhandled_input(event: InputEvent) -> void:
	# Mouse look
	if event is InputEventMouseMotion and Input.get_mouse_mode() == Input.MOUSE_MODE_CAPTURED:
		_yaw -= event.relative.x * mouse_sensitivity
		_pitch = clamp(_pitch - event.relative.y * mouse_sensitivity, min_pitch, max_pitch)

	# Jump buffer
	if event.is_action_pressed("jump"):
		_jump_buffer = jump_buffer_time

	# Grab / throw
	if event.is_action_pressed("grab"):
		if _carried_object:
			_throw_object()
		else:
			_try_grab()

	# Drop gently
	if event.is_action_pressed("drop") and _carried_object:
		_drop_object()

	# Unlock mouse (pause / debug)
	if event.is_action_pressed("ui_cancel"):
		if Input.get_mouse_mode() == Input.MOUSE_MODE_CAPTURED:
			Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
		else:
			Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)

# ─────────────────────────────────────────
func _physics_process(delta: float) -> void:
	_update_timers(delta)
	_handle_gravity(delta)
	_handle_jump()
	_handle_movement(delta)
	_update_camera(delta)
	_update_carry(delta)
	_rotate_mesh_to_velocity(delta)
	move_and_slide()
	if interact_ray.is_colliding():
		print("hitting: ", interact_ray.get_collider().name)
	var cam_forward = -camera.global_transform.basis.z
	print(cam_forward)
# ─────────────────────────────────────────
#  MOVEMENT
# ─────────────────────────────────────────
func _handle_movement(delta: float) -> void:
	var input_dir := Input.get_vector("move_left", "move_right", "move_forward", "move_back")
	_is_sprinting = Input.is_action_pressed("sprint") and input_dir.length() > 0.1

	var target_speed := sprint_speed if _is_sprinting else walk_speed

	# Direction relative to camera yaw only (not pitch)
	var cam_basis := Basis(Vector3.UP, deg_to_rad(_yaw))
	var direction := (cam_basis * Vector3(input_dir.x, 0, input_dir.y)).normalized()

	var accel := acceleration if is_on_floor() else air_friction
	var fric  := friction     if is_on_floor() else air_friction

	if direction.length() > 0.1:
		var horizontal := Vector3(velocity.x, 0, velocity.z)
		horizontal = horizontal.lerp(direction * target_speed, accel * delta)
		velocity.x = horizontal.x
		velocity.z = horizontal.z
		_current_speed = horizontal.length()
	else:
		# Apply friction
		var horizontal := Vector3(velocity.x, 0, velocity.z)
		horizontal = horizontal.lerp(Vector3.ZERO, fric * delta)
		velocity.x = horizontal.x
		velocity.z = horizontal.z
		_current_speed = horizontal.length()

# ─────────────────────────────────────────
#  GRAVITY & JUMP
# ─────────────────────────────────────────
func _handle_gravity(delta: float) -> void:
	if not is_on_floor():
		velocity.y -= gravity * delta
	else:
		velocity.y = max(velocity.y, -0.5)  # small snap, not zero (feels snappier)

func _handle_jump() -> void:
	var can_jump := is_on_floor() or _coyote_timer > 0.0
	if _jump_buffer > 0.0 and can_jump:
		velocity.y = jump_force
		_jump_buffer = 0.0
		_coyote_timer = 0.0

func _update_timers(delta: float) -> void:
	_jump_buffer = max(_jump_buffer - delta, 0.0)

	if _was_on_floor and not is_on_floor():
		_coyote_timer = coyote_time
	elif is_on_floor():
		_coyote_timer = 0.0
	else:
		_coyote_timer = max(_coyote_timer - delta, 0.0)

	_was_on_floor = is_on_floor()

# ─────────────────────────────────────────
#  CAMERA
# ─────────────────────────────────────────
func _update_camera(delta: float) -> void:
	# Smoothly rotate pivot
	var target_yaw := deg_to_rad(_yaw)
	var target_pitch := deg_to_rad(_pitch)

	camera_pivot.rotation.y = lerp_angle(camera_pivot.rotation.y, target_yaw, camera_smoothing * delta)
	spring_arm.rotation.x = lerp(spring_arm.rotation.x, target_pitch, camera_smoothing * delta)

# ─────────────────────────────────────────
#  MESH ROTATION (face direction of travel)
# ─────────────────────────────────────────
func _rotate_mesh_to_velocity(delta: float) -> void:
	var horizontal_vel := Vector3(velocity.x, 0, velocity.z)
	if horizontal_vel.length() > 0.5:
		var target_angle := atan2(horizontal_vel.x, horizontal_vel.z)
		mesh.rotation.y = lerp_angle(mesh.rotation.y, target_angle, 12.0 * delta)

# ─────────────────────────────────────────
#  GRAB SYSTEM (books!)
# ─────────────────────────────────────────
func _try_grab() -> void:
	var space_state = get_world_3d().direct_space_state
	var from = global_position + Vector3(0, 1.0, 0)
	var to = from + (-global_transform.basis.z * grab_range)
	var query = PhysicsRayQueryParameters3D.create(from, to)
	query.exclude = [self]
	query.collision_mask = 0xFFFFFFFF
	var result = space_state.intersect_ray(query)
	if result and result.collider is RigidBody3D and result.collider.is_in_group("book"):
		_carried_object = result.collider
		_carried_object.gravity_scale = 0.0
		print("grabbed: ", _carried_object.name)
		if _carried_object.has_method("on_grabbed"):
			_carried_object.on_grabbed()
func _drop_object() -> void:
	if not _carried_object:
		return
	_carried_object.gravity_scale = 1.0
	_carried_object.linear_velocity = velocity * 0.5  # carry momentum on drop
	if _carried_object.has_method("on_dropped"):
		_carried_object.on_dropped()
	_carried_object = null

func _throw_object() -> void:
	if not _carried_object:
		return
	_carried_object.gravity_scale = 1.0
	var throw_dir := -camera.global_transform.basis.z
	_carried_object.linear_velocity = throw_dir * throw_force + Vector3(0, 3.0, 0)
	if _carried_object.has_method("on_thrown"):
		_carried_object.on_thrown()
	_carried_object = null

func _update_carry(delta: float) -> void:
	if not _carried_object:
		return
	# Float object in front of camera
	var cam_forward := -camera.global_transform.basis.z
	_carry_target = camera.global_position + cam_forward * carry_distance + Vector3(0, -carry_height * 0.3, 0)

	# Smooth follow
	_carried_object.global_position = _carried_object.global_position.lerp(
		_carry_target, carry_smoothing * delta
	)
	# Kill rotation drift while carried
	_carried_object.angular_velocity = _carried_object.angular_velocity.lerp(Vector3.ZERO, 10.0 * delta)

# ─────────────────────────────────────────
#  PUBLIC HELPERS (called by game manager)
# ─────────────────────────────────────────
func is_carrying() -> bool:
	return _carried_object != null

func get_carried_object() -> RigidBody3D:
	return _carried_object

func is_sprinting() -> bool:
	return _is_sprinting

func get_current_speed() -> float:
	return _current_speed
