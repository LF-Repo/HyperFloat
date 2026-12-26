TARGET := iphone:clang:16.5:14.0
ARCHS := arm64 arm64e

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = HyperFloatPrefs

HyperFloatPrefs_FILES = HFRootListController.mm HFSettingsController.mm HFPreferences.mm
HyperFloatPrefs_FRAMEWORKS = UIKit Foundation CoreFoundation
HyperFloatPrefs_PRIVATE_FRAMEWORKS = Preferences
HyperFloatPrefs_CFLAGS = -fobjc-arc -I.. -F$(PREFERENCES_FRAMEWORK_DIR)
HyperFloatPrefs_LDFLAGS = -F$(PREFERENCES_FRAMEWORK_DIR)
ifeq ($(THEOS_PACKAGE_SCHEME),roothide)
HyperFloatPrefs_LDFLAGS += -lroothide
endif
HyperFloatPrefs_INSTALL_PATH = /Library/PreferenceBundles

include $(THEOS_MAKE_PATH)/bundle.mk
