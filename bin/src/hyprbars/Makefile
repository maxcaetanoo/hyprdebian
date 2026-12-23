CXX ?= g++
PKG_CONFIG ?= pkg-config
PORTABLE ?= 0

ifeq ($(PORTABLE),1)
ARCH_FLAGS ?= -march=x86-64
else
ARCH_FLAGS ?= -march=native
endif

ifeq ($(CXX),g++)
EXTRA_FLAGS = --no-gnu-unique
else
EXTRA_FLAGS =
endif

LIB_DIR ?= $(HOME)/.local/lib
PLUGIN_DIR ?= $(LIB_DIR)/hyprland/plugins
TARGET = $(PLUGIN_DIR)/libhyprbars.so

CXXFLAGS ?= -O2 $(ARCH_FLAGS) -s
CXXFLAGS += -fPIC -std=c++2b -Wno-c++11-narrowing
INCLUDES := $(shell $(PKG_CONFIG) --cflags pixman-1 libdrm hyprland libinput libudev wayland-server xkbcommon 2>/dev/null)

LIBS := -lcairo

SRC = main.cpp barDeco.cpp BarPassElement.cpp snapPreview.cpp
OBJ = $(SRC:.cpp=.o)
HDR = barDeco.hpp BarPassElement.hpp snapPreview.hpp globals.hpp

all: $(TARGET)

$(PLUGIN_DIR):
	mkdir -p $(PLUGIN_DIR)

%.o: %.cpp $(HDR)
	$(CXX) $(CXXFLAGS) $(EXTRA_FLAGS) $(INCLUDES) -c $< -o $@

$(TARGET): $(OBJ) | $(PLUGIN_DIR)
	$(CXX) -shared $(CXXFLAGS) $(LDFLAGS) $(EXTRA_FLAGS) $(OBJ) $(LIBS) -o $@.tmp && mv -f $@.tmp $@

clean:
	rm -f $(TARGET) $(OBJ)

.PHONY: all clean
