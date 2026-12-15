TARGET := iphone:clang:10.3:8.0
ARCHS = armv7

include $(THEOS)/makefiles/common.mk

APPLICATION_NAME = StraznikApp
StraznikApp_FILES = main.m SZAppDelegate.m
StraznikApp_FRAMEWORKS = UIKit WebKit Security
StraznikApp_CFLAGS = -fobjc-arc -Wno-deprecated-declarations

include $(THEOS_MAKE_PATH)/application.mk

# Ten sam interfejs co panel w sieci.
before-all::
	@cp ../server/index.html Resources/index.html
