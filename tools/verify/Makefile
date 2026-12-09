ARCHS = arm64 arm64e
TARGET = iphone:clang:16.5:16.0
THEOS_PACKAGE_SCHEME = roothide
FINALPACKAGE = 1
DEBUG = 0
include $(THEOS)/makefiles/common.mk

TOOL_NAME = ckverify
CK_VERIFY_VERSION ?= unrecorded
CK_VERIFY_SOURCE ?= unrecorded
ckverify_FILES = main.m AxsCacheKeeperNetworkVerification.m ../../AxsCacheKeeperNetworkCache.m
ckverify_CFLAGS = @$(THEOS_PROJECT_DIR)/../../CacheKeeperARCFlags.rsp -fblocks -I../..
ckverify_CFLAGS += -DAXS_CACHEKEEPER_VERIFY_VERSION=\"$(CK_VERIFY_VERSION)\"
ckverify_CFLAGS += -DAXS_CACHEKEEPER_VERIFY_SOURCE=\"$(CK_VERIFY_SOURCE)\"
ckverify_FRAMEWORKS = Foundation
ckverify_LIBRARIES = roothide substrate
ckverify_CODESIGN_FLAGS = -Sentitlements.plist -Idev.local.cachekeeper.verify
ckverify_INSTALL_PATH = /usr/bin
include $(THEOS_MAKE_PATH)/tool.mk
