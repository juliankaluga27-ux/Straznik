TARGET := iphone:clang:10.3:8.0
ARCHS = armv7
include $(THEOS)/makefiles/common.mk

TOOL_NAME = szhelper
szhelper_FILES = szhelper.c
szhelper_CFLAGS = -Wall -Wno-unused-function
szhelper_INSTALL_PATH = /usr/libexec/straznik
szhelper_CODESIGN_FLAGS = -S

include $(THEOS_MAKE_PATH)/tool.mk
