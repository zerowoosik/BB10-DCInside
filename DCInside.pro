APP_NAME = DCInside

CONFIG += qt warn_on cascades10
QT += network

LIBS += -lbbdata -lbbsystem

SOURCES += src/dcclient.cpp src/webpimage.cpp
HEADERS += src/dcclient.hpp src/webpimage.hpp

include(config.pri)
include(webp.pri)
