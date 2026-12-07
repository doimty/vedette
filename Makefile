export ARCHS = arm64 arm64e

THEOS_PACKAGE_SCHEME ?= roothide

export DEBUG = 0
export FINALPACKAGE = 1

export PREFIX ?= $(THEOS)/toolchain/Xcode11.xctoolchain/usr/bin/

ifeq ($(filter $(THEOS_PACKAGE_SCHEME),roothide rootless),)
$(error Supported package schemes: roothide rootless)
endif
export TARGET = iphone:clang:16.5:15.0
INSTALL_TARGET_PROCESSES = SpringBoard


include $(THEOS)/makefiles/common.mk

TWEAK_NAME = Vedette

# 1.2.0: the injected dylib is only the event forwarder. The policy engine is
# built into the vedetted launch daemon (vedetted/Makefile).
Vedette_FILES = Vedette.xm VDTProcessIdentity.c
Vedette_CFLAGS = -fobjc-arc -I$(THEOS_PROJECT_DIR)
# The forwarder no longer includes roothide.h (no jbroot paths), so module
# autolinking would drop libroothide; RootHide builds keep it linked like every
# other payload binary (release layout contract).
ifeq ($(THEOS_PACKAGE_SCHEME),roothide)
Vedette_LDFLAGS += -lroothide
endif

include $(THEOS_MAKE_PATH)/tweak.mk
SUBPROJECTS += vedetteprefs nicectl vedetted
include $(THEOS_MAKE_PATH)/aggregate.mk

before-package::
	python3 ci/stage_release.py --scheme "$(THEOS_PACKAGE_SCHEME)" --stage "$(THEOS_STAGING_DIR)"
