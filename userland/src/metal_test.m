/*
 * metal_test: what iOS here believes about Metal, and what it does with the answer.
 *
 * Nothing in iOS says a word when Metal is missing. A program asks for the system's device with
 * MTLCreateSystemDefaultDevice(); if there is none it gets nil, with no log line, no error and no
 * reason, and whatever the caller does next -- fall back, draw nothing, or stop at an assertion --
 * is all that is ever seen. This prints the whole chain instead, so that a failure somewhere above
 * can be told from a failure here.
 *
 * The chain is short, and every step of it is checked below:
 *
 *   1. Metal's MTLRegisterDevices() asks IOKit for the services of class "IOAcceleratorES" --
 *      that name, and no other, is the whole of how a GPU is found;
 *   2. of each such service it reads two string properties, "MetalPluginName" and
 *      "MetalPluginClassName";
 *   3. it loads /System/Library/Extensions/<MetalPluginName>.bundle and takes the class named by
 *      MetalPluginClassName, or the bundle's principal class;
 *   4. the class must be a subclass of Metal's own private _MTLDevice, or it is dropped;
 *   5. it is sent -initWithAcceleratorPort: with the service, and that object is the device.
 *      MTLCreateSystemDefaultDevice() hands out the one device of that list, under a dispatch_once:
 *      an empty list is an answer given once and kept, silently, for the life of the process.
 *
 * So the question "is there Metal" has exactly one answer, and no capability bit anywhere stands
 * in for it. What iOS publishes about graphics besides -- MobileGestalt's GraphicsFeatureSetClass
 * and GraphicsFeatureSetFallbacks, from the device tree's "graphics-featureset-class" and
 * "graphics-featureset-fallbacks" -- is read by CoreUI and CoreThemeDefinition to choose which
 * compiled artwork to take out of an asset catalog, not by anything that decides how to draw; it
 * is printed here to show that it says the iPhone X's "APPLE4" whether or not a device exists.
 *
 * The last part asks a framework that has a path without Metal whether that path works: CoreImage
 * runs a filter kernel over four pixels and the result is read back. It is the one thing here that
 * can answer "can this system process an image at all", which the camera and Photos both need.
 *
 *   usage: metal_test [davinci-gpu|render]
 */
#import <CoreFoundation/CoreFoundation.h>
#import <CoreImage/CoreImage.h>
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <Metal/Metal.h>
#import <OpenGLES/EAGL.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <signal.h>
#import <stdio.h>
#import <stdlib.h>
#import <spawn.h>
#import <sys/wait.h>
#import <time.h>
#import <unistd.h>

extern CFTypeRef MGCopyAnswer(CFStringRef key);

#define EXTENSIONS      "/System/Library/Extensions"

/*
 * Where a crash happened, in the addresses of the dyld shared cache as ipsw prints them.
 *
 * The cache is loaded at a sliding address, so a program counter means nothing by itself. The slide
 * is worked out from one symbol whose unslid address is known from the cache
 * (MTLCreateSystemDefaultDevice, 0x181a34b3c in 20F66 for iPhone10,3): slide = where it is now
 * minus where the cache says it is. Subtracting that from a program counter gives an address
 * `ipsw dyld a2s <cache> <address>` can name. The same trick is what src/inject.c does in reverse.
 */
#define MTL_CREATE_DEVICE_UNSLID 0x181a34b3cUL

static uintptr_t
cache_slide(void)
{
	return (uintptr_t)&MTLCreateSystemDefaultDevice - MTL_CREATE_DEVICE_UNSLID;
}

static void
fault(int sig, siginfo_t *info, void *uap)
{
	ucontext_t *uc = uap;
	uintptr_t slide = cache_slide();
	uintptr_t pc = 0, lr = 0, fp = 0;

	if (uc != NULL && uc->uc_mcontext != NULL) {
		pc = (uintptr_t)uc->uc_mcontext->__ss.__pc;
		lr = (uintptr_t)uc->uc_mcontext->__ss.__lr;
		fp = (uintptr_t)uc->uc_mcontext->__ss.__fp;
	}
	/* async-signal-safe enough for a diagnostic that is about to exit anyway */
	printf("metal_test:     signal %d at address %p\n", sig, info != NULL ? info->si_addr : NULL);
	printf("metal_test:     pc  %#lx unslid (cache slide %#lx)\n", pc - slide, slide);
	printf("metal_test:     lr  %#lx unslid\n", lr - slide);
	for (int i = 0; i < 8 && fp > 0x1000; i++) {
		uintptr_t next = ((uintptr_t *)fp)[0], ret = ((uintptr_t *)fp)[1];

		if (ret == 0) {
			break;
		}
		printf("metal_test:     #%d  %#lx unslid\n", i, ret - slide);
		if (next <= fp) {
			break;
		}
		fp = next;
	}
	_exit(99);
}

/*
 * Some of what is asked below can take the process down with it, so each such question is asked by
 * a fresh process: metal_test re-executes itself with the question as its argument (see main()).
 *
 * It must be a new process and not just a forked one. A forked child may not use Objective-C at
 * all when the parent had more than one thread, and metal_test does -- linking CoreImage and
 * OpenGLES is enough. A first attempt did fork, and every probe then died of SIGABRT inside the
 * runtime itself:
 *
 *   objc[98]: +[__NSCFNumber initialize] may have been in progress in another thread when fork()
 *   was called. We cannot safely call it or ignore it in the fork() child process. Crashing
 *   instead.
 *
 * -- objc_initializeAfterForkError, which says nothing whatever about CoreImage. exec() clears
 * that, because the runtime starts afresh.
 */
static void
in_a_new_process(const char *what, const char *argument, int secs)
{
	extern char **environ;
	char *const argv[] = { (char *)"/redwood/bin/metal_test", (char *)argument, NULL };
	pid_t pid;
	int status = 0, waited = 0;

	printf("metal_test: %s (asked by a process of its own)\n", what);
	if (posix_spawn(&pid, argv[0], NULL, NULL, argv, environ) != 0) {
		printf("metal_test:   cannot start %s %s\n", argv[0], argument);
		return;
	}
	while (waitpid(pid, &status, WNOHANG) == 0) {
		struct timespec ts = { .tv_sec = 0, .tv_nsec = 100 * 1000 * 1000 };

		nanosleep(&ts, NULL);
		if (++waited > secs * 10) {
			kill(pid, SIGKILL);
			waitpid(pid, &status, 0);
			printf("metal_test:   %s: still going after %d s, killed (it wedges here)\n", what, secs);
			return;
		}
	}
	if (WIFSIGNALED(status)) {
		printf("metal_test:   %s: died of signal %d\n", what, WTERMSIG(status));
	} else if (WEXITSTATUS(status) == 99) {
		printf("metal_test:   %s: it faulted, and said above where\n", what);
	} else if (WEXITSTATUS(status) != 0) {
		printf("metal_test:   %s: ended with status %d\n", what, WEXITSTATUS(status));
	}
}

/* A string property of an IOKit service, or NULL; the caller frees it. */
static char *
service_string(io_service_t service, const char *name)
{
	CFStringRef key = CFStringCreateWithCString(NULL, name, kCFStringEncodingUTF8);
	CFTypeRef value = IORegistryEntryCreateCFProperty(service, key, NULL, 0);
	char *text = NULL;

	CFRelease(key);
	if (value != NULL) {
		if (CFGetTypeID(value) == CFStringGetTypeID()) {
			text = calloc(1, 256);
			if (text != NULL && !CFStringGetCString(value, text, 256, kCFStringEncodingUTF8)) {
				free(text);
				text = NULL;
			}
		}
		CFRelease(value);
	}
	return text;
}

/* Step 1 and 2: the services Metal looks for, and the two properties it reads of each. */
static int
accelerators(void)
{
	io_iterator_t it = IO_OBJECT_NULL;
	CFMutableDictionaryRef matching = IOServiceMatching("IOAcceleratorES");
	kern_return_t kr;
	io_service_t service;
	int found = 0;

	if (matching == NULL) {
		printf("metal_test: IOServiceMatching(\"IOAcceleratorES\") failed\n");
		return 0;
	}
	/* IOServiceGetMatchingServices consumes the dictionary. */
	kr = IOServiceGetMatchingServices(MACH_PORT_NULL, matching, &it);
	if (kr != KERN_SUCCESS) {
		printf("metal_test: IOServiceGetMatchingServices failed, %#x\n", kr);
		return 0;
	}
	while ((service = IOIteratorNext(it)) != IO_OBJECT_NULL) {
		io_name_t name = { 0 };
		char *plugin = service_string(service, "MetalPluginName");
		char *class_name = service_string(service, "MetalPluginClassName");

		IORegistryEntryGetName(service, name);
		printf("metal_test:   IOAcceleratorES \"%s\": MetalPluginName %s, MetalPluginClassName %s\n",
		    name, plugin ? plugin : "(none)", class_name ? class_name : "(none)");
		free(plugin);
		free(class_name);
		IOObjectRelease(service);
		found++;
	}
	IOObjectRelease(it);
	if (found == 0) {
		printf("metal_test:   none: Metal will find no device at all\n");
	}
	return found;
}

/* What the registry does have that looks like a GPU, whatever its class is called. */
static void
gpu_services(void)
{
	static const char *const classes[] = { "HakiosGPU", "IOGPU", "AGXAccelerator", "IOAccelerator" };
	int found = 0;

	for (size_t i = 0; i < sizeof(classes) / sizeof(classes[0]); i++) {
		CFMutableDictionaryRef matching = IOServiceMatching(classes[i]);
		io_iterator_t it = IO_OBJECT_NULL;
		io_service_t service;

		if (matching == NULL || IOServiceGetMatchingServices(MACH_PORT_NULL, matching, &it) != KERN_SUCCESS) {
			continue;
		}
		while ((service = IOIteratorNext(it)) != IO_OBJECT_NULL) {
			io_name_t name = { 0 };
			char *client = service_string(service, "IOUserClientClass");

			IORegistryEntryGetName(service, name);
			printf("metal_test:   %s \"%s\": IOUserClientClass %s\n", classes[i], name,
			    client ? client : "(none)");
			free(client);
			IOObjectRelease(service);
			found++;
		}
		IOObjectRelease(it);
	}
	if (found == 0) {
		printf("metal_test:   none\n");
	}
}

/* Steps 3 and 4: could a plug-in bundle in this image be loaded and taken for a device at all. */
static void
plugins(void)
{
	NSFileManager *files = [NSFileManager defaultManager];
	NSArray<NSString *> *entries = [files contentsOfDirectoryAtPath:@EXTENSIONS error:NULL];
	Class device_class = objc_getClass("_MTLDevice");
	int bundles = 0;

	printf("metal_test:   Metal's own base class _MTLDevice: %s\n", device_class ? "there" : "not there");
	if (entries == nil) {
		printf("metal_test:   %s is not in this image: no plug-in could be loaded\n", EXTENSIONS);
		return;
	}
	for (NSString *entry in entries) {
		if (![entry hasSuffix:@".bundle"]) {
			continue;
		}
		NSString *path = [@EXTENSIONS stringByAppendingPathComponent:entry];
		NSBundle *bundle = [NSBundle bundleWithPath:path];
		NSString *executable = [bundle objectForInfoDictionaryKey:@"CFBundleExecutable"];
		NSString *principal = [bundle objectForInfoDictionaryKey:@"NSPrincipalClass"];
		Class loaded = Nil;
		const char *verdict;

		bundles++;
		/* Taking the class is what loads the bundle's code; it is the step that fails first. */
		loaded = principal != nil ? [bundle classNamed:principal] : [bundle principalClass];
		if (loaded == Nil) {
			verdict = "the class does not load";
		} else if (device_class == Nil) {
			verdict = "loaded, but there is no _MTLDevice to compare it with";
		} else if ([loaded isSubclassOfClass:device_class]) {
			verdict = "loaded, and a _MTLDevice: Metal would take it";
		} else {
			verdict = "loaded, but not a _MTLDevice: Metal would drop it";
		}
		printf("metal_test:   %s: executable %s, principal class %s -- %s\n", [entry UTF8String],
		    executable ? [executable UTF8String] : "(none)",
		    principal ? [principal UTF8String] : "(none)", verdict);
	}
	if (bundles == 0) {
		printf("metal_test:   no .bundle in %s\n", EXTENSIONS);
	}
}

/* Step 5, as a program sees it. */
static void
the_device(void)
{
	id<MTLDevice> device = MTLCreateSystemDefaultDevice();

	if (device == nil) {
		printf("metal_test:   MTLCreateSystemDefaultDevice() = nil (and says nothing about why)\n");
		return;
	}
	printf("metal_test:   MTLCreateSystemDefaultDevice() = \"%s\", class %s\n",
	    [[device name] UTF8String], class_getName([(id)device class]));
	printf("metal_test:   registry id %llu, unified memory %d, max threads per group %lu, "
	    "Apple family 1/4 %d/%d\n", (unsigned long long)[device registryID], (int)[device hasUnifiedMemory],
	    (unsigned long)[device maxThreadsPerThreadgroup].width,
	    (int)[device supportsFamily:MTLGPUFamilyApple1], (int)[device supportsFamily:MTLGPUFamilyApple4]);
}

/*
 * HakiosGPU exposes the MSM DRM GET_PARAM request as an IOKit struct call.
 * Query the ID separately from Metal so bring-up can check the kernel first.
 */
static int
davinci_gpu(void)
{
	enum { get_param = 0x40, msm_pipe_3d = 0x10, msm_param_chip_id = 0x03 };
	const uint32_t adreno_618 = 0x06010800;
	struct {
		uint32_t pipe, param;
		uint64_t value;
		uint32_t len, pad;
	} request = { .pipe = msm_pipe_3d, .param = msm_param_chip_id };
	_Static_assert(sizeof(request) == 24, "HakiosGPU GET_PARAM layout");

	io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault,
	    IOServiceMatching("HakiosGPU"));
	if (service == IO_OBJECT_NULL) {
		fprintf(stderr, "metal_test: HakiosGPU service absent; check Adreno bring-up logs\n");
		return 1;
	}

	io_connect_t connection = IO_OBJECT_NULL;
	kern_return_t status = IOServiceOpen(service, mach_task_self(), 0, &connection);
	IOObjectRelease(service);
	if (status != KERN_SUCCESS) {
		fprintf(stderr, "metal_test: opening HakiosGPU failed: %#x\n", (unsigned)status);
		return 1;
	}

	size_t reply_size = sizeof(request);
	status = IOConnectCallStructMethod(connection, get_param,
	    &request, sizeof(request), &request, &reply_size);
	IOServiceClose(connection);
	if (status != KERN_SUCCESS || reply_size != sizeof(request)) {
		fprintf(stderr, "metal_test: chip ID query failed: %#x, reply %zu bytes\n",
		    (unsigned)status, reply_size);
		return 1;
	}

	/* The kernel packs the speed bin in the high 32 bits. */
	uint32_t chip_id = (uint32_t)request.value;
	printf("metal_test: HakiosGPU chip ID %#010x\n", (unsigned)chip_id);
	if (chip_id != adreno_618) {
		fprintf(stderr, "metal_test: expected davinci Adreno 618 (%#010x)\n", (unsigned)adreno_618);
		return 1;
	}
	return 0;
}

/*
 * Run in its own process with a timeout. The clear and draw use different
 * colors so a backend that only implements clears cannot pass the readback.
 */
static int
metal_render(void)
{
	id<MTLDevice> device = MTLCreateSystemDefaultDevice();
	if (device == nil) {
		fprintf(stderr, "metal_test: no Metal device for render test\n");
		return 1;
	}
	printf("metal_test: rendering on %s\n", device.name.UTF8String);

	NSString *source = @"#include <metal_stdlib>\n"
	    "using namespace metal;\n"
	    "vertex float4 vs(uint i [[vertex_id]]) {\n"
	    "  const float2 p[] = {float2(-1,-1), float2(3,-1), float2(-1,3)};\n"
	    "  return float4(p[i], 0, 1);\n"
	    "}\n"
	    "fragment float4 fs() { return float4(0, 1, 0, 1); }\n";
	NSError *error = nil;
	id<MTLLibrary> library = [device newLibraryWithSource:source options:nil error:&error];
	if (library == nil) {
		fprintf(stderr, "metal_test: shader compilation failed: %s\n",
		    error ? error.description.UTF8String : "no error detail");
		return 1;
	}

	MTLRenderPipelineDescriptor *pipeline_desc = [MTLRenderPipelineDescriptor new];
	pipeline_desc.vertexFunction = [library newFunctionWithName:@"vs"];
	pipeline_desc.fragmentFunction = [library newFunctionWithName:@"fs"];
	pipeline_desc.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
	if (pipeline_desc.vertexFunction == nil || pipeline_desc.fragmentFunction == nil) {
		fprintf(stderr, "metal_test: compiled library is missing a shader entry point\n");
		return 1;
	}
	error = nil;
	id<MTLRenderPipelineState> pipeline = [device newRenderPipelineStateWithDescriptor:pipeline_desc
	    error:&error];
	if (pipeline == nil) {
		fprintf(stderr, "metal_test: render pipeline creation failed: %s\n",
		    error ? error.description.UTF8String : "no error detail");
		return 1;
	}

	enum { width = 16, height = 16, channels = 4 };
	MTLTextureDescriptor *texture_desc = [MTLTextureDescriptor
	    texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
	    width:width height:height mipmapped:NO];
	texture_desc.storageMode = MTLStorageModeShared;
	texture_desc.usage = MTLTextureUsageRenderTarget;
	id<MTLTexture> texture = [device newTextureWithDescriptor:texture_desc];
	id<MTLCommandQueue> queue = [device newCommandQueue];
	id<MTLCommandBuffer> commands = [queue commandBuffer];
	if (texture == nil || commands == nil) {
		fprintf(stderr, "metal_test: could not allocate a target or command buffer\n");
		return 1;
	}

	MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
	pass.colorAttachments[0].texture = texture;
	pass.colorAttachments[0].loadAction = MTLLoadActionClear;
	pass.colorAttachments[0].clearColor = MTLClearColorMake(1, 0, 0, 1);
	pass.colorAttachments[0].storeAction = MTLStoreActionStore;
	id<MTLRenderCommandEncoder> encoder = [commands renderCommandEncoderWithDescriptor:pass];
	if (encoder == nil) {
		fprintf(stderr, "metal_test: could not create a render encoder\n");
		return 1;
	}

	[encoder setRenderPipelineState:pipeline];
	[encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
	[encoder endEncoding];
	printf("metal_test: submitting render commands\n");
	[commands commit];
	[commands waitUntilCompleted];
	if (commands.status != MTLCommandBufferStatusCompleted) {
		NSError *command_error = commands.error;
		fprintf(stderr, "metal_test: render commands ended with status %lu: %s\n",
		    (unsigned long)commands.status,
		    command_error ? command_error.description.UTF8String : "no error detail");
		return 1;
	}

	uint8_t pixels[height][width][channels] = { 0 };
	[texture getBytes:pixels bytesPerRow:sizeof(pixels[0])
	    fromRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0];
	for (unsigned y = 0; y < height; y++) {
		for (unsigned x = 0; x < width; x++) {
			const uint8_t *pixel = pixels[y][x];
			if (pixel[0] != 0 || pixel[1] != 255 || pixel[2] != 0 || pixel[3] != 255) {
				fprintf(stderr, "metal_test: pixel (%u,%u) was %u %u %u %u, expected 0 255 0 255\n",
				    x, y, (unsigned)pixel[0], (unsigned)pixel[1],
				    (unsigned)pixel[2], (unsigned)pixel[3]);
				return 1;
			}
		}
	}
	printf("metal_test: Metal render passed (%u pixels)\n", (unsigned)(width * height));
	return 0;
}

/* What iOS publishes about graphics besides: artwork, not rendering (see the note above). */
static void
gestalt(void)
{
	static const char *const keys[] = {
		"GraphicsFeatureSetClass", "GraphicsFeatureSetFallbacks", "ArtworkDeviceSubType",
		"HasExtendedColorDisplay", "main-screen-class", "DeviceSupportsMetal",
	};

	for (size_t i = 0; i < sizeof(keys) / sizeof(keys[0]); i++) {
		CFStringRef key = CFStringCreateWithCString(NULL, keys[i], kCFStringEncodingUTF8);
		CFTypeRef answer = MGCopyAnswer(key);
		CFStringRef text = answer ? CFCopyDescription(answer) : NULL;
		char line[256] = "(none)";

		if (text != NULL) {
			CFStringGetCString(text, line, sizeof(line), kCFStringEncodingUTF8);
			CFRelease(text);
		}
		printf("metal_test:   %s = %s\n", keys[i], line);
		if (answer != NULL) {
			CFRelease(answer);
		}
		CFRelease(key);
	}
}

/*
 * A framework that has a path without Metal: CoreImage. A filter kernel is run over four pixels
 * and the result read back, which tells whether this system can process an image at all.
 */
/* `options` is nil for the default context, or a dictionary to ask for something else. */
static NSDictionary *coreimage_options;
/* ... or the context is made over an EAGLContext of ours instead (coreimage_eagl). */
static int coreimage_over_eagl;

/*
 * The way back for CoreImage, if there is one. iOS 16.5's CoreImage carries a whole second back
 * end on OpenGL ES -- CI::GLContext, CI::GLMainProgram, CI::GLTextureManager beside the
 * CI::MetalContext family -- it is linked against OpenGLES, it compiles its shaders as GLSL (not
 * AIR), and CIGLIsUsable() is compiled to "return 1". The public way in is
 * +[CIContext contextWithEAGLContext:], and the one thing it wants of the library underneath,
 * CIEAGLContextTexImageIOSurface, is a call src/eagl.c already answers for CoreAnimation. So: make
 * an EAGLContext (which on an image built with GL=1, on a phone with gpu=1, is our Mesa behind
 * src/eagl.c) and hand it over.
 */
#define HAKIOS_GL      "/redwood/lib/libhakios.gl.dylib"

static EAGLContext *
make_eagl(void)
{
	EAGLContext *gl;

	/*
	 * Our OpenGL ES has to be put behind EAGLContext in THIS process first. libhakios.dylib does
	 * it only for backboardd (src/inject.c, opengl_es(), which is called for that name alone), and
	 * the way it does it -- replacing methods of EAGLContext through the ObjC runtime -- is local
	 * to a process. The library installs itself from a constructor, so loading it is enough; what
	 * it replaced it says itself in lines "hakios-gl:". Without this, EAGLContext here would be
	 * iOS's own, which is AppleMetalGLRenderer over Metal -- the thing that is missing.
	 */
	if (access(HAKIOS_GL, R_OK) != 0) {
		printf("metal_test:   %s is not in this image: build it with GL=1\n", HAKIOS_GL);
		return nil;
	}
	/*
	 * coreimage_over_eagl == 2: Mesa's software driver instead of the phone's GPU. Worth asking
	 * separately, because the window server already holds the GPU while this runs: if freedreno
	 * cannot have it too, softpipe still answers the question that matters -- whether CoreImage's
	 * OpenGL ES back end works at all behind an EAGLContext of ours.
	 */
	if (coreimage_over_eagl == 2) {
		setenv("OSMESA_SOFTWARE", "1", 1);
		printf("metal_test:   OSMESA_SOFTWARE=1: Mesa's software driver, not the GPU\n");
	}
	if (dlopen(HAKIOS_GL, RTLD_NOW) == NULL) {
		printf("metal_test:   %s: %s\n", HAKIOS_GL, dlerror());
		return nil;
	}
	printf("metal_test:   %s loaded; EAGLContext is ours now\n", HAKIOS_GL);
	gl = [[EAGLContext alloc] initWithAPI:kEAGLRenderingAPIOpenGLES3];

	if (gl == nil) {
		printf("metal_test:   no OpenGL ES 3 context; trying 2\n");
		gl = [[EAGLContext alloc] initWithAPI:kEAGLRenderingAPIOpenGLES2];
	}
	if (gl == nil) {
		printf("metal_test:   no EAGLContext at all: this image has no OpenGL ES\n");
		return nil;
	}
	printf("metal_test:   EAGLContext: %s, API %d\n", class_getName([gl class]), (int)[gl API]);
	if (![EAGLContext setCurrentContext:gl]) {
		printf("metal_test:   the EAGLContext would not become current\n");
	}
	return gl;
}

static void
coreimage(void)
{
	@autoreleasepool {
		CIContext *context;
		CIImage *source, *result;
		CIFilter *filter;
		CGImageRef image;
		CGRect rect = CGRectMake(0, 0, 4, 4);
		unsigned char pixels[4 * 4 * 4];
		CGColorSpaceRef space;
		CGContextRef bitmap;

		/* said before the call, not after: this is the call that was dying */
		printf("metal_test:   asking for a CIContext (%s)...\n", coreimage_over_eagl ? "over an EAGLContext"
		    : coreimage_options == nil ? "the default one" : "software renderer");
		if (coreimage_over_eagl) {
			EAGLContext *gl = make_eagl();

			if (gl == nil) {
				return;
			}
			context = [CIContext contextWithEAGLContext:gl];
		} else {
			context = [CIContext contextWithOptions:coreimage_options];
		}
		if (context == nil) {
			printf("metal_test:   no CIContext: CoreImage cannot work here\n");
			return;
		}
		/*
		 * Which of CoreImage's two backends the default context took. iOS 16.5 has both:
		 * CI::GLContext (with CI::GLMainProgram, CI::GLTextureManager) and CI::MetalContext
		 * (with CI::MetalDAG, CI::MetalKernel); -[CIContext initWithOptions:] chooses between
		 * them by CIGLIsUsable(). -isOpenGLBased and -device are private, so they are asked for
		 * only if they are there.
		 */
		printf("metal_test:   CIContext: %s\n", class_getName([context class]));
		/*
		 * Sent through a typed objc_msgSend, not -performSelector:, because -isOpenGLBased
		 * returns a BOOL and not an object: ARC would take the return value for one.
		 */
		SEL gl_sel = @selector(isOpenGLBased);
		if ([context respondsToSelector:gl_sel]) {
			BOOL (*ask)(id, SEL) = (BOOL (*)(id, SEL))objc_msgSend;
			printf("metal_test:   backend: %s\n", ask(context, gl_sel)
			    ? "OpenGL ES (CI::GLContext)" : "Metal (CI::MetalContext)");
		} else {
			printf("metal_test:   backend: -isOpenGLBased is not there to ask\n");
		}
		SEL dev_sel = @selector(device);
		if ([context respondsToSelector:dev_sel]) {
			id (*ask_device)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
			id device = ask_device(context, dev_sel);
			printf("metal_test:   the context's Metal device: %s\n",
			    device ? class_getName([device class]) : "nil");
		}
		/* orange, inverted by a kernel: 1, 0.5, 0 -> 0, 0.5, 1 */
		source = [[CIImage imageWithColor:[CIColor colorWithRed:1.0 green:0.5 blue:0.0]]
		    imageByCroppingToRect:rect];
		filter = [CIFilter filterWithName:@"CIColorInvert"];
		if (filter == nil) {
			printf("metal_test:   no CIColorInvert filter\n");
			return;
		}
		[filter setValue:source forKey:kCIInputImageKey];
		result = [filter valueForKey:kCIOutputImageKey];
		if (result == nil) {
			printf("metal_test:   the filter gave no image\n");
			return;
		}
		printf("metal_test:   running the filter kernel...\n");
		image = [context createCGImage:result fromRect:rect];
		if (image == NULL) {
			printf("metal_test:   CoreImage did not render: a filter kernel cannot run here\n");
			return;
		}
		memset(pixels, 0, sizeof(pixels));
		space = CGColorSpaceCreateDeviceRGB();
		bitmap = CGBitmapContextCreate(pixels, 4, 4, 8, 4 * 4, space,
		    kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
		if (bitmap != NULL) {
			CGContextDrawImage(bitmap, rect, image);
			printf("metal_test:   CoreImage rendered: first pixel %u %u %u %u (inverted orange is about 0 128 255 255)\n",
			    pixels[0], pixels[1], pixels[2], pixels[3]);
			CGContextRelease(bitmap);
		} else {
			printf("metal_test:   CoreImage rendered, but the pixels could not be read back\n");
		}
		CGColorSpaceRelease(space);
		CGImageRelease(image);
	}
}

int
main(int argc, char **argv)
{
	struct sigaction sa = { 0 };

	/* every line as it happens: a call that kills the process must not take the log with it */
	setvbuf(stdout, NULL, _IONBF, 0);
	/* and where it died, since the kernel's report never arrives here (see fault()) */
	sa.sa_sigaction = fault;
	sa.sa_flags = SA_SIGINFO;
	sigaction(SIGSEGV, &sa, NULL);
	sigaction(SIGBUS, &sa, NULL);
	sigaction(SIGILL, &sa, NULL);
	sigaction(SIGABRT, &sa, NULL);
	sigaction(SIGTRAP, &sa, NULL);

	/* one question, asked by a process of its own (see in_a_new_process) */
	if (argc > 1) {
		if (strcmp(argv[1], "davinci-gpu") == 0) {
			return davinci_gpu();
		} else if (strcmp(argv[1], "render") == 0) {
			@autoreleasepool {
				return metal_render();
			}
		} else if (strcmp(argv[1], "ci-default") == 0) {
			coreimage();
		} else if (strcmp(argv[1], "ci-software") == 0) {
			coreimage_options = @{ @"kCIContextUseSoftwareRenderer": @YES };
			coreimage();
		} else if (strcmp(argv[1], "ci-eagl") == 0) {
			coreimage_over_eagl = 1;
			coreimage();
		} else if (strcmp(argv[1], "ci-eagl-software") == 0) {
			coreimage_over_eagl = 2;
			coreimage();
		} else if (strcmp(argv[1], "plugins") == 0) {
			plugins();
		} else {
			printf("metal_test: no such question: %s\n", argv[1]);
			return 2;
		}
		return 0;
	}

	printf("metal_test: the services Metal looks for (IOAcceleratorES)\n");
	accelerators();
	printf("metal_test: what the registry has that is a GPU\n");
	gpu_services();
	printf("metal_test: the device a program gets\n");
	the_device();
	in_a_new_process("a Metal render with pixel readback", "render", 30);
	printf("metal_test: what iOS publishes about graphics (artwork, not rendering)\n");
	gestalt();
	printf("metal_test: CoreImage, which has a path without Metal\n");
	/*
	 * The ones that matter go first: a session can run out before the end, and these are the
	 * answer everything else is waiting for. The default context is known to crash in
	 * CI::GLContext::init() with no GL context to work with (see docs/metal.md), so the question
	 * is whether giving it one -- ours, Mesa behind src/eagl.c -- is enough.
	 */
	in_a_new_process("a CIContext over an EAGLContext (the GPU)", "ci-eagl", 120);
	in_a_new_process("a CIContext over an EAGLContext (software Mesa)", "ci-eagl-software", 180);
	in_a_new_process("the default CIContext", "ci-default", 60);
	in_a_new_process("a software-renderer CIContext", "ci-software", 60);
	/*
	 * Last on purpose: taking a bundle's principal class loads that bundle's code and runs its
	 * initialisers -- for AGXMetalA11.bundle, Apple's own driver for the A11's GPU, which this
	 * image does carry.
	 */
	in_a_new_process("loading the plug-in bundles of " EXTENSIONS, "plugins", 90);
	return 0;
}
