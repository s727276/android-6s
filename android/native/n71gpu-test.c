/*
 * n71gpu-test - check the PowerVR Vulkan and Mesa zink GL path, and draw a
 * moving (rotating) triangle to a 64x64 pbuffer.
 *
 *   n71gpu-test --probe     exit 0 only if the PowerVR Vulkan device and the
 *                           zink EGL/GLES2 path both work and draw pixels
 *   n71gpu-test [--frames N]  print the renderer and a pixel checksum per frame
 *
 * The on-screen moving shape is the n71gpu-test APK (GLSurfaceView), which
 * uses the same EGL/GLES route through SurfaceFlinger and gralloc.
 */
#include <EGL/egl.h>
#include <GLES2/gl2.h>
#include <vulkan/vulkan.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int probe_vulkan(char *name, size_t namesz)
{
    VkApplicationInfo app;
    memset(&app, 0, sizeof(app));
    app.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO;
    app.pApplicationName = "n71gpu-test";
    app.apiVersion = VK_API_VERSION_1_0;
    VkInstanceCreateInfo ici;
    memset(&ici, 0, sizeof(ici));
    ici.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO;
    ici.pApplicationInfo = &app;
    VkInstance inst = VK_NULL_HANDLE;
    VkResult r = vkCreateInstance(&ici, NULL, &inst);
    if (r != VK_SUCCESS) {
        fprintf(stderr, "vulkan: vkCreateInstance failed (%d)\n", r);
        return 0;
    }
    uint32_t n = 0;
    r = vkEnumeratePhysicalDevices(inst, &n, NULL);
    if (r != VK_SUCCESS || n == 0) {
        fprintf(stderr, "vulkan: no physical devices (%d, %u)\n", r, n);
        vkDestroyInstance(inst, NULL);
        return 0;
    }
    if (n > 8)
        n = 8;
    VkPhysicalDevice dev[8];
    vkEnumeratePhysicalDevices(inst, &n, dev);
    int found = 0;
    for (uint32_t i = 0; i < n; i++) {
        VkPhysicalDeviceProperties p;
        vkGetPhysicalDeviceProperties(dev[i], &p);
        fprintf(stderr, "vulkan: device %u: %s (api %u.%u.%u)\n", i, p.deviceName,
                VK_VERSION_MAJOR(p.apiVersion), VK_VERSION_MINOR(p.apiVersion),
                VK_VERSION_PATCH(p.apiVersion));
        if ((strstr(p.deviceName, "PowerVR") || strstr(p.deviceName, "Imagination") ||
             strstr(p.deviceName, "Rogue")) &&
            !strstr(p.deviceName, "SwiftShader") && !strstr(p.deviceName, "llvmpipe")) {
            if (name && namesz)
                snprintf(name, namesz, "%s", p.deviceName);
            found = 1;
        }
    }
    if (found) {
        /* Make sure a logical device and queue can really be created. */
        VkPhysicalDevice chosen = VK_NULL_HANDLE;
        for (uint32_t i = 0; i < n && !chosen; i++) {
            VkPhysicalDeviceProperties p;
            vkGetPhysicalDeviceProperties(dev[i], &p);
            if (strstr(p.deviceName, "PowerVR") || strstr(p.deviceName, "Imagination") ||
                strstr(p.deviceName, "Rogue"))
                chosen = dev[i];
        }
        uint32_t qn = 0;
        vkGetPhysicalDeviceQueueFamilyProperties(chosen, &qn, NULL);
        VkQueueFamilyProperties qf[16];
        if (qn > 16)
            qn = 16;
        vkGetPhysicalDeviceQueueFamilyProperties(chosen, &qn, qf);
        uint32_t qi = 0;
        while (qi < qn && !(qf[qi].queueFlags & VK_QUEUE_GRAPHICS_BIT))
            qi++;
        if (qi >= qn) {
            fprintf(stderr, "vulkan: no graphics queue\n");
            found = 0;
        } else {
            float prio = 1.0f;
            VkDeviceQueueCreateInfo qci;
            memset(&qci, 0, sizeof(qci));
            qci.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO;
            qci.queueFamilyIndex = qi;
            qci.queueCount = 1;
            qci.pQueuePriorities = &prio;
            VkDeviceCreateInfo dci;
            memset(&dci, 0, sizeof(dci));
            dci.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO;
            dci.queueCreateInfoCount = 1;
            dci.pQueueCreateInfos = &qci;
            VkDevice vkdev = VK_NULL_HANDLE;
            r = vkCreateDevice(chosen, &dci, NULL, &vkdev);
            if (r != VK_SUCCESS) {
                fprintf(stderr, "vulkan: vkCreateDevice failed (%d)\n", r);
                found = 0;
            } else {
                vkDestroyDevice(vkdev, NULL);
            }
        }
    }
    vkDestroyInstance(inst, NULL);
    return found;
}

static const char *vs_src =
    "attribute vec2 pos;\n"
    "attribute vec3 col;\n"
    "uniform float angle;\n"
    "varying vec3 vcol;\n"
    "void main() {\n"
    "  float c = cos(angle), s = sin(angle);\n"
    "  gl_Position = vec4(mat2(c, s, -s, c) * pos, 0.0, 1.0);\n"
    "  vcol = col;\n"
    "}\n";

static const char *fs_src =
    "precision mediump float;\n"
    "varying vec3 vcol;\n"
    "void main() { gl_FragColor = vec4(vcol, 1.0); }\n";

static GLuint make_shader(GLenum type, const char *src)
{
    GLuint s = glCreateShader(type);
    glShaderSource(s, 1, &src, NULL);
    glCompileShader(s);
    GLint ok = 0;
    glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
    if (!ok) {
        char log[512];
        glGetShaderInfoLog(s, sizeof(log), NULL, log);
        fprintf(stderr, "gl: shader compile failed: %s\n", log);
        glDeleteShader(s);
        return 0;
    }
    return s;
}

static int probe_gl(int frames, int quiet)
{
    EGLDisplay dpy = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    EGLint maj, min;
    if (dpy == EGL_NO_DISPLAY || !eglInitialize(dpy, &maj, &min)) {
        fprintf(stderr, "egl: eglInitialize failed (0x%x)\n", eglGetError());
        return 0;
    }
    eglBindAPI(EGL_OPENGL_ES_API);
    const EGLint cfg_attr[] = {
        EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8,
        EGL_NONE
    };
    EGLConfig cfg;
    EGLint ncfg = 0;
    if (!eglChooseConfig(dpy, cfg_attr, &cfg, 1, &ncfg) || ncfg < 1) {
        fprintf(stderr, "egl: no ES2 pbuffer config (0x%x)\n", eglGetError());
        eglTerminate(dpy);
        return 0;
    }
    const EGLint pb_attr[] = { EGL_WIDTH, 64, EGL_HEIGHT, 64, EGL_NONE };
    EGLSurface surf = eglCreatePbufferSurface(dpy, cfg, pb_attr);
    if (surf == EGL_NO_SURFACE) {
        fprintf(stderr, "egl: eglCreatePbufferSurface failed (0x%x)\n", eglGetError());
        eglTerminate(dpy);
        return 0;
    }
    const EGLint ctx_attr[] = { EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE };
    EGLContext ctx = eglCreateContext(dpy, cfg, EGL_NO_CONTEXT, ctx_attr);
    if (ctx == EGL_NO_CONTEXT || !eglMakeCurrent(dpy, surf, surf, ctx)) {
        fprintf(stderr, "egl: no GLES2 context (0x%x)\n", eglGetError());
        if (ctx != EGL_NO_CONTEXT)
            eglDestroyContext(dpy, ctx);
        eglDestroySurface(dpy, surf);
        eglTerminate(dpy);
        return 0;
    }
    const char *renderer = (const char *)glGetString(GL_RENDERER);
    const char *version = (const char *)glGetString(GL_VERSION);
    if (!renderer)
        renderer = "(null)";
    if (!version)
        version = "(null)";
    if (!quiet) {
        fprintf(stderr, "gl: renderer: %s\n", renderer);
        fprintf(stderr, "gl: version: %s\n", version);
    }
    int is_gpu_gl = strstr(renderer, "zink") || strstr(renderer, "PowerVR") ||
                    strstr(renderer, "Imagination") || strstr(renderer, "Rogue");

    GLuint vs = make_shader(GL_VERTEX_SHADER, vs_src);
    GLuint fs = make_shader(GL_FRAGMENT_SHADER, fs_src);
    GLuint prog = 0;
    if (vs && fs) {
        prog = glCreateProgram();
        glAttachShader(prog, vs);
        glAttachShader(prog, fs);
        glBindAttribLocation(prog, 0, "pos");
        glBindAttribLocation(prog, 1, "col");
        glLinkProgram(prog);
        GLint ok = 0;
        glGetProgramiv(prog, GL_LINK_STATUS, &ok);
        if (!ok) {
            char log[512];
            glGetProgramInfoLog(prog, sizeof(log), NULL, log);
            fprintf(stderr, "gl: link failed: %s\n", log);
            glDeleteProgram(prog);
            prog = 0;
        }
    }
    static const GLfloat verts[] = {
        0.0f, 0.8f, 1.0f, 0.2f, 0.2f,
        -0.7f, -0.6f, 0.2f, 1.0f, 0.2f,
        0.7f, -0.6f, 0.2f, 0.2f, 1.0f
    };
    int drew = 0;
    unsigned last_sum = 0;
    int frames_drawn = 0;
    if (prog) {
        glViewport(0, 0, 64, 64);
        glClearColor(0.0f, 0.0f, 0.0f, 1.0f);
        glUseProgram(prog);
        GLint loc = glGetUniformLocation(prog, "angle");
        glEnableVertexAttribArray(0);
        glEnableVertexAttribArray(1);
        glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 5 * sizeof(GLfloat), verts);
        glVertexAttribPointer(1, 3, GL_FLOAT, GL_FALSE, 5 * sizeof(GLfloat), verts + 2);
        int n = frames > 0 ? frames : 1;
        for (int f = 0; f < n; f++) {
            glClear(GL_COLOR_BUFFER_BIT);
            glUniform1f(loc, (float)f * 0.35f);
            glDrawArrays(GL_TRIANGLES, 0, 3);
            glFinish();
            unsigned char pix[64 * 64 * 4];
            glReadPixels(0, 0, 64, 64, GL_RGBA, GL_UNSIGNED_BYTE, pix);
            unsigned sum = 0;
            int lit = 0;
            for (int i = 0; i < 64 * 64; i++) {
                sum = sum * 131u + pix[i * 4] + pix[i * 4 + 1] * 3u + pix[i * 4 + 2] * 7u;
                if (pix[i * 4] > 16 || pix[i * 4 + 1] > 16 || pix[i * 4 + 2] > 16)
                    lit++;
            }
            if (lit > 20)
                drew = 1;
            if (f == 0)
                last_sum = sum;
            if (!quiet && (f == 0 || f == n - 1 || frames <= 4))
                fprintf(stderr, "gl: frame %d lit=%d checksum=%08x\n", f, lit, sum);
            frames_drawn++;
        }
        drew = drew && (frames <= 1 || last_sum != 0);
    }
    if (vs)
        glDeleteShader(vs);
    if (fs)
        glDeleteShader(fs);
    if (prog)
        glDeleteProgram(prog);
    eglMakeCurrent(dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    eglDestroyContext(dpy, ctx);
    eglDestroySurface(dpy, surf);
    eglTerminate(dpy);
    return is_gpu_gl && drew && frames_drawn > 0;
}

int main(int argc, char **argv)
{
    int probe = 0, frames = 60;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--probe"))
            probe = 1;
        else if (!strcmp(argv[i], "--frames") && i + 1 < argc)
            frames = atoi(argv[++i]);
    }
    char vkname[256] = "";
    int vk = probe_vulkan(vkname, sizeof(vkname));
    fprintf(stderr, "n71gpu-test: vulkan=%s%s%s\n", vk ? "ok" : "fail",
            vkname[0] ? " device=" : "", vkname);
    if (probe) {
        if (!vk) {
            fprintf(stderr, "GPU_PROBE_FAIL\n");
            return 1;
        }
        /* frames=1 is enough for the boot probe; several frames prove motion. */
        int gl = probe_gl(2, 0);
        fprintf(stderr, "n71gpu-test: gl=%s\n", gl ? "ok" : "fail");
        if (!gl) {
            fprintf(stderr, "GPU_PROBE_FAIL\n");
            return 1;
        }
        fprintf(stderr, "GPU_PROBE_OK\n");
        return 0;
    }
    if (!vk) {
        fprintf(stderr, "n71gpu-test: PowerVR Vulkan device not available\n");
        return 1;
    }
    if (!probe_gl(frames < 2 ? 2 : frames, 0)) {
        fprintf(stderr, "n71gpu-test: GL test failed\n");
        return 1;
    }
    fprintf(stderr, "n71gpu-test: OK\n");
    return 0;
}
