include $(THEOS)/makefiles/common.mk

TOOL_NAME = vedetted
# The whole policy engine lives here since 1.2.0; the tweak dylib (Vedette.xm)
# only forwards RunningBoard state changes and launch self-reports.
vedetted_FILES = main.mm ../VDTSelfLimit.c ../VDTEngine.mm ../VDTProcessManager.mm ../VDTShared.mm ../VDTProbe.mm \
	../VDTNiceRuntime.mm ../VDTNiceShared.mm ../VDTNiceStore.c ../VDTNicePolicy.c \
	../VDTResourceRuntime.mm ../VDTResourceShared.mm ../VDTResourceSystemBackend.mm \
	../VDTResourceSystemIO.c ../VDTResourceApply.c ../VDTMemoryPolicy.c ../VDTJetsamPolicy.c \
	../VDTPolicyTransition.c ../VDTProcessIdentity.c ../VDTBundleIdentity.mm ../VDTBundleRules.c
vedetted_FRAMEWORKS = Foundation CoreFoundation MobileCoreServices
vedetted_CODESIGN_FLAGS = -SEntitlements.plist
vedetted_CFLAGS = -fobjc-arc -I$(CURDIR)/.. -I$(THEOS_PROJECT_DIR) -I$(THEOS_PROJECT_DIR)/..
vedetted_INSTALL_PATH = /usr/libexec
include $(THEOS_MAKE_PATH)/tool.mk
