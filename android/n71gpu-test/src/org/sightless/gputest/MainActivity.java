package org.sightless.gputest;

import android.app.Activity;
import android.opengl.GLES20;
import android.opengl.GLSurfaceView;
import android.os.Bundle;
import android.os.SystemClock;
import android.util.Log;
import android.view.Gravity;
import android.widget.FrameLayout;
import android.widget.TextView;

import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.FloatBuffer;
import java.nio.IntBuffer;

import javax.microedition.khronos.egl.EGLConfig;
import javax.microedition.khronos.opengles.GL10;

/**
 * Sightless OS GPU test: a rotating triangle and a sliding square drawn with
 * GLES2 through Mesa zink on the PowerVR Vulkan driver. The renderer string
 * and frame count are shown on screen and in logcat (tag N71GPUTest).
 */
public class MainActivity extends Activity {
    private static final String TAG = "N71GPUTest";
    private GLSurfaceView view;
    private TextView label;
    private TestRenderer renderer;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        view = new GLSurfaceView(this);
        view.setEGLContextClientVersion(2);
        renderer = new TestRenderer();
        view.setRenderer(renderer);
        view.setRenderMode(GLSurfaceView.RENDERMODE_CONTINUOUSLY);

        label = new TextView(this);
        label.setTextColor(0xFFFFFFFF);
        label.setTextSize(14);
        label.setGravity(Gravity.TOP | Gravity.START);
        label.setPadding(24, 24, 24, 24);
        label.setText("Sightless GPU Test\nstarting...");

        FrameLayout root = new FrameLayout(this);
        root.addView(view);
        root.addView(label);
        setContentView(root);
    }

    @Override
    protected void onResume() {
        super.onResume();
        view.onResume();
    }

    @Override
    protected void onPause() {
        super.onPause();
        view.onPause();
    }

    private class TestRenderer implements GLSurfaceView.Renderer {
        private int program;
        private int aPos, uAngle, uOffset, uAspect, uScale;
        private FloatBuffer triangle, square;
        private float aspect = 1.0f;
        private long startMs;

        private FloatBuffer buf(float[] v) {
            FloatBuffer b = ByteBuffer.allocateDirect(v.length * 4)
                    .order(ByteOrder.nativeOrder()).asFloatBuffer();
            b.put(v).position(0);
            return b;
        }

        private int shader(int type, String src) {
            int s = GLES20.glCreateShader(type);
            GLES20.glShaderSource(s, src);
            GLES20.glCompileShader(s);
            IntBuffer ok = IntBuffer.allocate(1);
            GLES20.glGetShaderiv(s, GLES20.GL_COMPILE_STATUS, ok);
            if (ok.get(0) == 0) {
                throw new RuntimeException("shader: " + GLES20.glGetShaderInfoLog(s));
            }
            return s;
        }

        private int link(String vs, String fs) {
            int p = GLES20.glCreateProgram();
            GLES20.glAttachShader(p, shader(GLES20.GL_VERTEX_SHADER, vs));
            GLES20.glAttachShader(p, shader(GLES20.GL_FRAGMENT_SHADER, fs));
            GLES20.glLinkProgram(p);
            IntBuffer ok = IntBuffer.allocate(1);
            GLES20.glGetProgramiv(p, GLES20.GL_LINK_STATUS, ok);
            if (ok.get(0) == 0) {
                throw new RuntimeException("link: " + GLES20.glGetProgramInfoLog(p));
            }
            return p;
        }

        @Override
        public void onSurfaceCreated(GL10 unused, EGLConfig config) {
            String renderer = GLES20.glGetString(GLES20.GL_RENDERER);
            String version = GLES20.glGetString(GLES20.GL_VERSION);
            Log.i(TAG, "GL_RENDERER=" + renderer + " GL_VERSION=" + version);
            startMs = SystemClock.uptimeMillis();
            triangle = buf(new float[] {
                    0.0f, 0.32f,
                    -0.32f, -0.24f,
                    0.32f, -0.24f
            });
            square = buf(new float[] {
                    -0.18f, -0.18f,
                    0.18f, -0.18f,
                    -0.18f, 0.18f,
                    0.18f, 0.18f
            });
            String vs = "attribute vec2 a_pos;\n"
                    + "uniform float u_angle;\n"
                    + "uniform vec2 u_offset;\n"
                    + "uniform float u_aspect;\n"
                    + "void main() {\n"
                    + "  float c = cos(u_angle), s = sin(u_angle);\n"
                    + "  vec2 p = mat2(c, s, -s, c) * a_pos;\n"
                    + "  p += u_offset;\n"
                    + "  gl_Position = vec4(p.x / u_aspect, p.y, 0.0, 1.0);\n"
                    + "}\n";
            String fs = "precision mediump float;\n"
                    + "uniform vec3 u_color;\n"
                    + "void main() { gl_FragColor = vec4(u_color, 1.0); }\n";
            program = link(vs, fs);
            aPos = GLES20.glGetAttribLocation(program, "a_pos");
            uAngle = GLES20.glGetUniformLocation(program, "u_angle");
            uOffset = GLES20.glGetUniformLocation(program, "u_offset");
            uAspect = GLES20.glGetUniformLocation(program, "u_aspect");
            uScale = GLES20.glGetUniformLocation(program, "u_color");
            GLES20.glClearColor(0.03f, 0.05f, 0.12f, 1.0f);
            final String info = "Renderer: " + renderer + "\nGL: " + version;
            runOnUiThread(new Runnable() {
                public void run() { label.setText("Sightless GPU Test\n" + info); }
            });
        }

        @Override
        public void onSurfaceChanged(GL10 unused, int width, int height) {
            GLES20.glViewport(0, 0, width, height);
            aspect = height > 0 ? (float) width / (float) height : 1.0f;
        }

        @Override
        public void onDrawFrame(GL10 unused) {
            float t = (SystemClock.uptimeMillis() - startMs) / 1000.0f;
            GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT);
            GLES20.glUseProgram(program);
            // Rotating triangle in the upper half.
            GLES20.glDisable(GLES20.GL_BLEND);
            triangle.position(0);
            GLES20.glVertexAttribPointer(aPos, 2, GLES20.GL_FLOAT, false, 8, triangle);
            GLES20.glEnableVertexAttribArray(aPos);
            GLES20.glUniform1f(uAngle, t * 1.2f);
            GLES20.glUniform2f(uOffset, 0.0f, 0.28f);
            GLES20.glUniform1f(uAspect, aspect);
            GLES20.glUniform3f(uScale, 1.0f, 0.25f, 0.2f);
            GLES20.glDrawArrays(GLES20.GL_TRIANGLES, 0, 3);

            // Sliding square in the lower half.
            float ox = (float) Math.sin(t * 1.8f) * (aspect * 0.55f);
            square.position(0);
            GLES20.glVertexAttribPointer(aPos, 2, GLES20.GL_FLOAT, false, 8, square);
            GLES20.glEnableVertexAttribArray(aPos);
            GLES20.glUniform1f(uAngle, t * 0.7f);
            GLES20.glUniform2f(uOffset, ox, -0.38f);
            GLES20.glUniform3f(uScale, 0.2f, 0.9f, 0.4f);
            GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4);

            final int frame = (int) (t * 2.0f);
            if (frame % 30 == 0) {
                final String renderer = GLES20.glGetString(GLES20.GL_RENDERER);
                runOnUiThread(new Runnable() {
                    public void run() {
                        label.setText("Sightless GPU Test\nRenderer: " + renderer
                                + "\nframes: " + frame);
                    }
                });
            }
        }
    }
}
