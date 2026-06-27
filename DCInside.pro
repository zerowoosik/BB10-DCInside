APP_NAME = DCInside

CONFIG += qt warn_on cascades10
QT += network

LIBS += -lbbdata

SOURCES += src/dcclient.cpp
HEADERS += src/dcclient.hpp

include(config.pri)
