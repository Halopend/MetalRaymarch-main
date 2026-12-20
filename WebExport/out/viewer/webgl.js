// Threshold web viewer, WebGL backend (three.js). The page holds the GLSL in
// <script id="scene-fs"> and <script id="post-fs">; everything else is core.js,
// and the drawing code is webgl-backend.js.
import { run } from './core.js';
import { createWebGL } from './webgl-backend.js';

run(createWebGL);
