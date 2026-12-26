TARGET := iphone:clang:16.5:14.0
ARCHS = arm64
INSTALL_TARGET_PROCESSES = StraznikPanel
include $(THEOS)/makefiles/common.mk

APPLICATION_NAME = StraznikPanel
StraznikPanel_FILES = main.m SZPanelDelegate.m SZNotify.m
StraznikPanel_FRAMEWORKS = UIKit WebKit SafariServices UserNotifications BackgroundTasks
StraznikPanel_CFLAGS = -fobjc-arc
StraznikPanel_RESOURCE_DIRS = Resources

include $(THEOS_MAKE_PATH)/application.mk
