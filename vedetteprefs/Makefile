TARGET := iphone:clang:16.5:15.0

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = VedettePrefs

VedettePrefs_FILES = $(wildcard *.m) $(wildcard ChoicyPreferences/*.m) ../VDTShared.mm ../VDTNiceShared.mm ../VDTNiceStore.c ../VDTBundleIdentity.mm ../VDTBundleRules.c ../VDTResourceShared.mm ../VDTJetsamPolicy.c ../VDTMemoryPolicy.c
VedettePrefs_FRAMEWORKS = UIKit UniformTypeIdentifiers
VedettePrefs_PRIVATE_FRAMEWORKS = Preferences
VedettePrefs_EXTRA_FRAMEWORKS = AltList
VedettePrefs_INSTALL_PATH = /Library/PreferenceBundles
VedettePrefs_CFLAGS = -fobjc-arc -I$(THEOS_PROJECT_DIR)
VedettePrefs_LDFLAGS += -F$(THEOS)/sdks/iPhoneOS16.5.sdk/System/Library/PrivateFrameworks
VedettePrefs_LDFLAGS += -Wl,-rpath,@loader_path/../../Frameworks

include $(THEOS_MAKE_PATH)/bundle.mk
