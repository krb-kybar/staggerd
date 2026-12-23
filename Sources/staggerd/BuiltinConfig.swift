extension Config {
    /// The whole configuration (a subset of the i3 config format). It is part of the binary
    /// on purpose: staggerd reads no config file, so there is no file for another program
    /// to edit. After changing it, run ./install.sh and turn the Accessibility switch back on.
    ///
    /// A raw string: backslashes and quotes below mean exactly what they say.
    static let builtIn = #"""
# staggerd config, ported from https://github.com/bartushk/.vim/blob/master/i3_config
# Compiled into the binary: edit this file, then run ./install.sh to rebuild.
#
# Differences from the Linux i3 config:
#   * $mod is cmd (the key in the same place as alt on a PC keyboard).
#   * "split v" is on $mod+d instead of $mod+v, so cmd+v still pastes.
#   * There is no resize mode ($mod+r); cmd+r keeps its normal meaning.
#   * "fullscreen toggle" is on $mod+Shift+d instead of $mod+f, so cmd+f still searches.
#   * Linux-only programs are replaced with macOS equivalents (see the comments below).

set $mod cmd

# Font for window titles (accepted for i3 compatibility, staggerd ignores it).
font pango:monospace 8

# Use Mouse+$mod to drag floating windows (accepted for i3 compatibility, staggerd ignores it).
floating_modifier $mod

# i3 has no gaps by default
gaps inner 0
gaps outer 0

# i3: new_window 1pixel
default_border pixel 1

# kill focused window
bindsym $mod+Shift+q kill

# start dmenu (a program launcher)
# i3: bindsym $mod+i exec dmenu_run
# staggerd has a built-in dmenu-style launcher. "all" lists applications and the
# programs on $PATH. Return opens the selection, Shift+Return runs the typed text
# as a shell command, Escape cancels.
bindsym $mod+i launcher all

# change focus
bindsym $mod+h focus left
bindsym $mod+j focus down
bindsym $mod+k focus up
bindsym $mod+l focus right

# alternatively, you can use the cursor keys:
bindsym $mod+Left focus left
bindsym $mod+Down focus down
bindsym $mod+Up focus up
bindsym $mod+Right focus right

# move focused window
bindsym $mod+Shift+h move left
bindsym $mod+Shift+j move down
bindsym $mod+Shift+k move up
bindsym $mod+Shift+l move right

# alternatively, you can use the cursor keys:
bindsym $mod+Shift+Left move left
bindsym $mod+Shift+Down move down
bindsym $mod+Shift+Up move up
bindsym $mod+Shift+Right move right

# split in horizontal orientation
#bindsym $mod+h split h

# split in vertical orientation
# (i3: $mod+v; moved to $mod+d so cmd+v still pastes)
bindsym $mod+d split v

# enter fullscreen mode for the focused container
# (i3: $mod+f; moved to $mod+Shift+d so cmd+f still searches)
bindsym $mod+Shift+d fullscreen toggle

# change container layout (stacked, toggle split)
# (i3: $mod+w layout tabbed; removed so cmd+w still closes windows/tabs)
bindsym $mod+s layout stacking
bindsym $mod+e layout toggle split

# toggle tiling / floating
bindsym $mod+Shift+space floating toggle

# change focus between tiling / floating windows
# NOTE: this takes cmd+space away from Spotlight while staggerd runs.
bindsym $mod+space focus mode_toggle

# focus the parent container
# (i3: $mod+a; removed so cmd+a still selects all)
#bindsym $mod+a focus parent

# focus the child container
#bindsym $mod+d focus child

# switch to workspace
bindsym $mod+1 workspace 1
bindsym $mod+2 workspace 2
bindsym $mod+3 workspace 3
bindsym $mod+4 workspace 4
bindsym $mod+5 workspace 5
bindsym $mod+6 workspace 6
bindsym $mod+7 workspace 7
bindsym $mod+8 workspace 8
bindsym $mod+9 workspace 9
bindsym $mod+0 workspace 10

# move focused container to workspace
bindsym $mod+Shift+1 move container to workspace 1
bindsym $mod+Shift+2 move container to workspace 2
bindsym $mod+Shift+3 move container to workspace 3
bindsym $mod+Shift+4 move container to workspace 4
bindsym $mod+Shift+5 move container to workspace 5
bindsym $mod+Shift+6 move container to workspace 6
bindsym $mod+Shift+7 move container to workspace 7
bindsym $mod+Shift+8 move container to workspace 8
bindsym $mod+Shift+9 move container to workspace 9
bindsym $mod+Shift+0 move container to workspace 10

# move the current workspace to monitor 1/2/3 (numbered left to right)
bindsym option+Shift+1 move workspace to output 1
bindsym option+Shift+2 move workspace to output 2
bindsym option+Shift+3 move workspace to output 3

# re-apply the config (runs exec_always lines and key remaps again)
bindsym $mod+Shift+c reload
# restart staggerd inplace (reload and rescan windows)
bindsym $mod+Shift+r restart
# exit staggerd, after a confirmation dialog (i3: i3-nagbar). SIGTERM makes staggerd
# restore all windows and quit, the same as the menu bar item.
bindsym $mod+Shift+e exec osascript -e 'display dialog "You pressed the exit shortcut. Do you really want to exit staggerd?" buttons {"Cancel", "Yes, exit staggerd"} default button "Cancel" with icon caution' && pkill -TERM -U "$(id -u)" -x staggerd

# resize mode ($mod+r in i3) removed so cmd+r keeps its normal meaning.
# Resize by dragging the edge between two windows instead.

# i3bar: staggerd shows workspaces in the macOS menu bar instead, so this block is ignored.
bar {
        status_command i3status
}

# Key remaps (system-wide while staggerd runs, cleared when it exits).
# Syntax: remap <from-key> <to-key>, e.g. "remap capslock ctrl" or "remap capslock escape".
remap capslock f10

# lock the screen (i3: i3lock) without sleeping the display. Built into staggerd:
# needs no Accessibility or Automation permission.
bindsym $mod+u lock
"""#
}
