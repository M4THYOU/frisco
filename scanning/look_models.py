"""Offline reconstruction for any segmented object."""
import numpy as np


def finish_freeform(mesh):
    """Clean the extracted density surface while keeping the original vertex colors."""
    import trimesh
    from scipy import sparse

    original = np.asarray(mesh.vertices)
    faces = np.asarray(mesh.faces)
    a, b = faces.ravel(), np.roll(faces, -1, axis=1).ravel()
    graph = sparse.coo_matrix((np.ones(len(a), np.float32), (a, b)), shape=(len(original),) * 2).tocsr()
    count, labels = sparse.csgraph.connected_components(graph, directed=False)
    if count > 1:
        parts = labels[faces[:, 0]]
        areas = np.bincount(parts, weights=mesh.area_faces)
        # Tiny detached specks are common. Keep substantial parts, and
        # leave the entire set intact if there are many small components.
        specks = areas < 0.0012 * areas.sum()
        if areas[specks].sum() < 0.008 * areas.sum():
            faces = faces[~specks[parts]]

    # Alternating Laplacian steps reduce voxel stair steps with little
    # shrinkage. Bound movement at thin tips and preserve face orientation.
    graph = graph + graph.T
    graph = sparse.diags(1 / np.maximum(1, graph.sum(1).A1)) @ graph
    vertices = original
    for _ in range(4):
        for amount in (0.54, -0.57):
            vertices = vertices + amount * (graph @ vertices - vertices)
    shift = vertices - original
    length = np.maximum(np.linalg.norm(shift, axis=1), 1e-12)
    vertices = original + shift * np.minimum(1, 0.003 * max(mesh.extents) / length)[:, None]

    def normals(points):
        x, y, z = (points[idx] for idx in faces.T)
        return np.cross(y - x, z - x)

    previous = normals(original)
    for _ in range(5):
        flipped = (previous * normals(vertices)).sum(1) <= 0
        if not np.any(flipped):
            break
        vertices[faces[flipped]] = original[faces[flipped]]
    else:
        vertices = original

    clean_mesh = trimesh.Trimesh(
        vertices=vertices, faces=faces, vertex_colors=mesh.visual.vertex_colors, process=False
    )
    clean_mesh.remove_unreferenced_vertices()
    return clean_mesh


def reconstruct(t, path):
    import single

    i = t.best
    mask = t.matte(i)
    image = t.image(i)
    mesh = single.generate(single.model(), single.cut(image, mask), None, n=160)
    if len(mesh.faces) < 100 or not np.isfinite(mesh.vertices).all():
        raise ValueError("Empty reconstruction")
    mesh = finish_freeform(mesh)
    mesh.apply_translation(-mesh.bounding_box.centroid)
    mesh.apply_scale(0.25 / max(mesh.extents))
    mesh.export(path, include_normals=True)
    # A low score can indicate that a single component was detected.
    row = t.rows[i]
    partial = bool(row["confidence"] < 0.40 or row["edge"] > 2.5)
    return {"kind": "object", "indices": [i], "partial": partial, "yaw": -15, "pitch": 9}
