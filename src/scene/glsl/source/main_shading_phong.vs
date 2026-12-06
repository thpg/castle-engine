/* Phong shading GLSL vertex shader.
   Used by ../castlerendererinternalshader.pas to construct the final shader.
   When you change this file, rerun `make' and then recompile Pascal sources.
*/

/* Plug into PLUG-DECLARATIONS-EARLY things that need to be defined
   before uniforms below, like definition of CASTLE_HAS_NORMALS.
   TODO: Can we unify this with PLUG-DECLARATIONS? */
/* PLUG-DECLARATIONS-EARLY */

uniform mat4 castle_ModelViewMatrix;
uniform mat4 castle_ProjectionMatrix;
attribute vec4 castle_Vertex;
#ifdef CASTLE_CACHE_DEFORMATION
uniform int castle_DeformationMode; // 0: original, 1: capture, 2: ready mesh
#ifdef CASTLE_INSTANCE_DEFORMATION
varying vec4 castle_CachedPositionPadded;
varying vec4 castle_CachedNormalPadded;
#endif
varying vec3 castle_CachedPosition;
varying vec3 castle_CachedNormal;
varying vec4 castle_CachedTangent;
mat4 skinMatrix;
#ifdef CASTLE_CACHE_DEFORMATION_TANGENTS
attribute vec4 castle_Tangent;
#endif
#endif


#if defined(CASTLE_HAS_NORMALS)
uniform mat3 castle_NormalMatrix;
attribute vec3 castle_Normal;
#endif

/* PLUG-DECLARATIONS */

/* VARYING-PASSTHROUGH-GEOMETRY-SHADERS */
varying vec4 castle_vertex_eye;
/* VARYING-PASSTHROUGH-GEOMETRY-SHADERS */
varying vec3 castle_normal_eye;

#if defined(COLOR_PER_VERTEX_RGB)
attribute vec3 castle_ColorPerVertex;
varying vec3 castle_ColorPerVertexFragment;
#elif defined(COLOR_PER_VERTEX_RGB_ALPHA)
attribute vec4 castle_ColorPerVertex;
varying vec4 castle_ColorPerVertexFragment;
#endif

/* Include fragment shader utilities used by both Gouraud and Phong shading. */
/* CASTLE-COMMON-CODE */

/* CASTLE-MAIN-BEGIN */
void main(void)
{
  #ifdef COLOR_PER_VERTEX
  castle_ColorPerVertexFragment = castle_ColorPerVertex;
  #endif

  #ifdef CASTLE_INSTANCE_DEFORMATION_READY
  // The linked ready program has no active skin/PSD/cloth deformation inputs.
  vec4 vertex_object;
  vec3 normal_object;
  castle_LoadInstancePose(vertex_object,normal_object);
  skinMatrix = mat4(1.0);
  castle_CachedPosition = vertex_object.xyz;
  #else
  vec4 vertex_object = castle_Vertex;
  vec3 normal_object =
    #if defined(CASTLE_HAS_NORMALS)
    castle_Normal;
    #else
    /* When CASTLE_HAS_NORMALS not defined, then TShader.NeedsNormals = false.
       Renderer may then not define castle_Normal attribute at all,
       so we cannot use it (using it causes invisible objects on ATI GPUs,
       even though undefined normal_object value is not used by anything;
       see
       https://github.com/castle-engine/castle-engine/issues/462
       https://trello.com/c/QH9d9A8o/92-bug-unable-to-see-and-use-gizmos )
    */
    vec3(0.0, 0.0, 1.0);
    #endif

  #ifdef CASTLE_CACHE_DEFORMATION
  if (castle_DeformationMode != 2) {
  #endif
  /* PLUG: vertex_object_space_change (vertex_object, normal_object) */
  /* PLUG: vertex_object_space (vertex_object, normal_object) */
  #ifdef CASTLE_CACHE_DEFORMATION
  } else {
    #ifdef CASTLE_INSTANCE_DEFORMATION
    castle_LoadInstancePose(vertex_object,normal_object);
    #endif
    // Cached tangents have already received the native skin transform.
    skinMatrix = mat4(1.0);
  }
  castle_CachedPosition = vertex_object.xyz;
  #ifdef CASTLE_INSTANCE_DEFORMATION
  if (castle_DeformationMode == 1 || castle_DeformationMode == 3) {
  castle_CachedPositionPadded = vertex_object;
  castle_CachedNormalPadded = vec4(normal_object, 0.0);
  #endif
  castle_CachedNormal = normal_object;
  vec4 cache_tangent = vec4(0.0, 0.0, 0.0, 1.0);
  #ifdef CASTLE_CACHE_DEFORMATION_TANGENTS
  cache_tangent = castle_Tangent;
  /* PLUG: tangent_object_space (cache_tangent) */
  #endif
  castle_CachedTangent = cache_tangent;
  #ifdef CASTLE_INSTANCE_DEFORMATION_FUSED
  if (castle_DeformationMode == 3)
    castle_StoreInstancePose(vertex_object,normal_object,cache_tangent);
  #endif
  if (castle_DeformationMode == 1) {
    gl_Position = vec4(0.0, 0.0, 0.0, 1.0);
    return;
  }
  #ifdef CASTLE_INSTANCE_DEFORMATION
  }
  #endif
  #endif
  #endif // CASTLE_INSTANCE_DEFORMATION_READY


  castle_vertex_eye = castle_ModelViewMatrix * vertex_object;

  castle_normal_eye =
    #if defined(CASTLE_HAS_NORMALS)
    /* Although we will normalize it again in the fragment shader
       (otherwise interpolated result could be shorter < 1, imagine a case
       when normals point the almost opposite directions on the opposite
       vertexes), we also have to normalize it in vertex shader (otherwise
       a much longer normal on one vertex would pull all the interpolated
       normals, thus making their direction invalid in fragment shaders). */
    normalize(castle_NormalMatrix * normal_object);
    #else
    vec3(0.0, 0.0, 1.0);
    #endif

  /* PLUG: vertex_eye_space (castle_vertex_eye, castle_normal_eye) */
  /* PLUG: vertex_eye_space_extended (castle_vertex_eye, castle_normal_eye, normal_object) */

  gl_Position = castle_ProjectionMatrix * castle_vertex_eye;
}
/* CASTLE-MAIN-END */
