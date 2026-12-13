"""Procedural car model generation tools (OBJ + MTL export for SceneKit)."""

from .mesh_utils import DEFAULT_MATERIALS, CarMeshBuilder, ensure_outward_winding

__all__ = ["CarMeshBuilder", "DEFAULT_MATERIALS", "ensure_outward_winding"]
