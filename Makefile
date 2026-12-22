THEOS ?= /opt/theos
PREFERENCES_FRAMEWORK_DIR ?= $(THEOS)/frameworks
export THEOS
export PREFERENCES_FRAMEWORK_DIR

TARGET := iphone:clang:16.5:14.0
ARCHS := arm64 arm64e
INSTALL_TARGET_PROCESSES = SpringBoard
THEOS_PACKAGE_SCHEME ?= roothide
export THEOS_PACKAGE_SCHEME

TARGET_CODESIGN = ldid
TARGET_CODESIGN_FLAGS = -S

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = HyperFloat

HyperFloat_FILES = Tweak.xm HyperFloatingWindow.m HyperFloatingViewController.m
HyperFloat_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-undeclared-selector
ifeq ($(THEOS_PACKAGE_SCHEME),roothide)
HyperFloat_LDFLAGS = -lroothide
endif
HyperFloat_FRAMEWORKS = UIKit Foundation CoreGraphics QuartzCore
HyperFloat_INSTALL_PATH = /Library/MobileSubstrate/DynamicLibraries

include $(THEOS_MAKE_PATH)/tweak.mk
SUBPROJECTS += hyperfloatprefs
include $(THEOS_MAKE_PATH)/aggregate.mk
