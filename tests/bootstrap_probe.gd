extends "res://scripts/main.gd"

# Stubs UI-touching methods so bootstrap_state() can run on a bare instance
# in --script mode where the main.tscn nodes are not instantiated.
# Must be load()-ed at runtime, never referenced statically.

func apply_orientation_lock_ui() -> void:
	pass

func apply_priority_order() -> void:
	pass

func render_priority_controls() -> void:
	pass
