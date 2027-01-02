THEOS ?= /opt/theos
PREFERENCES_FRAMEWORK_DIR ?= $(THEOS)/frameworks
export THEOS
export PREFERENCES_FRAMEWORK_DIR

APP_VERSION := $(strip $(shell cat VERSION.txt))
export APP_VERSION
THEOS_PACKAGE_BASE_VERSION = $(APP_VERSION)
PACKAGE_VERSION = $(APP_VERSION)

TARGET := iphone:clang:16.5:14.0
ARCHS := arm64 arm64e
INSTALL_TARGET_PROCESSES = SpringBoard
THEOS_PACKAGE_SCHEME ?= roothide
export THEOS_PACKAGE_SCHEME

TARGET_CODESIGN = ldid
TARGET_CODESIGN_FLAGS = -S

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = HyperFloat HyperFloatCamera

HyperFloat_FILES = \
	Tweak.xm \
	HyperFloatingWindow.m \
	HyperFloatingViewController.m \
	HyperWindowManager.m \
	HyperSidebarManager.m \
	HyperFloatSpringBoardFeatures.m \
	HyperFloatNotificationFeatures.m
HyperFloat_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-undeclared-selector -DHF_VERSION_RAW=\"$(APP_VERSION)\"
ifeq ($(THEOS_PACKAGE_SCHEME),roothide)
HyperFloat_LDFLAGS = -lroothide
endif
HyperFloat_FRAMEWORKS = UIKit Foundation CoreGraphics QuartzCore IOKit
HyperFloat_INSTALL_PATH = /Library/MobileSubstrate/DynamicLibraries

HyperFloatCamera_FILES = POCameraCompatibility.m
HyperFloatCamera_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-undeclared-selector
HyperFloatCamera_FRAMEWORKS = Foundation
HyperFloatCamera_LDFLAGS = -lsubstrate
ifeq ($(THEOS_PACKAGE_SCHEME),roothide)
HyperFloatCamera_LDFLAGS += -lroothide
endif
HyperFloatCamera_INSTALL_PATH = /Library/MobileSubstrate/DynamicLibraries

include $(THEOS_MAKE_PATH)/tweak.mk
SUBPROJECTS += hyperfloatprefs
include $(THEOS_MAKE_PATH)/aggregate.mk
