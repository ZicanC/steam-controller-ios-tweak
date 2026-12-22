// A controller layout as Steam writes them, made up for the tests of the editor. It has two
// action sets and a layer with names in two languages, and everything in it that cannot be
// taken over as it is: there is a note of every kind about it (SCSteamNoteKind). One of them is
// that a file has no end, and so it has none.

#import <Foundation/Foundation.h>

#define FULL_PRESS(what) "{ activators { Full_Press { bindings { binding \"" what "\" } } } }\n"

static NSString *const kSteamLayout =
@"\"controller_mappings\"\n{\n version 3\n title \"#title\"\n controller_type controller_neptune\n"
 " localization {\n"
 "  english { title \"Layout for a Test\" foot \"On Foot\" car Driving aim Aiming run Sprint honk Honk }\n"
 "  schinese { title \"测试用的布局\" foot 步行 car 驾驶 aim 瞄准 run 冲刺 honk 喇叭 }\n }\n"
 " actions { Foot { title \"#foot\" } Car { title \"#car\" } }\n"
 " action_layers { Aim { title \"#aim\" parent_set_name Foot } }\n"
 // On foot.
 " group { id 0 mode four_buttons inputs {\n"
 "  button_a { activators { Full_Press { bindings { binding \"xinput_button A\" } } Long_Press { bindings { binding \"key_press LEFT_SHIFT, #run\" } } } }\n"
 "  button_b " FULL_PRESS("xinput_button X")
 "  button_x { activators { Full_Press { bindings { binding \"key_press W\" binding \"key_press SPACE\" binding \"key_press LEFT_BRACKET\" } } } }\n"
 "  button_y " FULL_PRESS("mouse_button LEFT") " } }\n"
 " group { id 1 mode dpad inputs { dpad_north " FULL_PRESS("xinput_button DPAD_UP") " dpad_south " FULL_PRESS("mouse_wheel SCROLL_DOWN") " } }\n"
 " group { id 2 mode trigger inputs { click " FULL_PRESS("controller_action hold_layer 3 0 0") " } settings { output_trigger 1 } }\n"
 " group { id 3 mode trigger settings { output_trigger 2 } }\n"
 " group { id 4 mode joystick_move }\n"
 " group { id 5 mode joystick_mouse }\n"
 " group { id 6 mode radial_menu }\n"
 " group { id 7 mode absolute_mouse inputs { click { activators { Soft_Press { bindings { binding \"xinput_button JOYSTICK_RIGHT\" } } } } } }\n"
 " group { id 8 mode gyro_to_joystick }\n"
 " group { id 9 mode switches inputs {\n"
 "  left_bumper " FULL_PRESS("xinput_button SHOULDER_LEFT") " right_bumper " FULL_PRESS("xinput_button SHOULDER_RIGHT")
 "  button_escape " FULL_PRESS("xinput_button START") " button_menu " FULL_PRESS("controller_action CHANGE_PRESET 2 0 0")
 "  button_back_left_upper " FULL_PRESS("controller_action SCREENSHOT")
 "  button_back_right_upper { activators { chord { bindings { binding \"xinput_button B\" } settings { gyro_ratchet_button_mask 12 gyro_ratchet_button_requireany_or_all 1 } } } }\n"
 "  button_back_left { activators { Full_Press { bindings { binding \"xinput_button A\" binding \"xinput_button B\" binding \"xinput_button X\" binding \"xinput_button Y\"\n"
 "   binding \"xinput_button DPAD_UP\" binding \"xinput_button DPAD_DOWN\" binding \"xinput_button DPAD_LEFT\" binding \"xinput_button DPAD_RIGHT\" binding \"xinput_button START\" } } } }\n"
 "  button_back_right " FULL_PRESS("mode_shift dpad 20") " } }\n"
 // In the car.
 " group { id 20 mode hologram }\n"
 " group { id 21 mode gyro_to_mouse }\n"
 " group { id 22 mode flickstick }\n"
 " group { id 23 mode scrollwheel inputs { scroll_wheel_list_0 " FULL_PRESS("xinput_button A") " scroll_wheel_list_1 " FULL_PRESS("xinput_button B") " } }\n"
 " group { id 24 mode mouse_region }\n"
 " group { id 25 mode single_button inputs { click " FULL_PRESS("xinput_button A") " } }\n"
 " group { id 26 mode switches inputs {\n"
 "  left_bumper " FULL_PRESS("game_action Car Honk, #honk") " right_bumper " FULL_PRESS("controller_action CHANGE_PRESET 9 0 0")
 "  button_menu " FULL_PRESS("controller_action CHANGE_PRESET 1 0 0") " } }\n"
 // While aiming.
 " group { id 30 mode four_buttons inputs { button_a " FULL_PRESS("xinput_button B") " button_b " FULL_PRESS("key_press E") " } }\n"
 " preset { id 0 name Foot group_source_bindings { 0 \"button_diamond active\" 1 \"dpad active\" 2 \"left_trigger active\" 3 \"right_trigger active\"\n"
 "  4 \"joystick active\" 5 \"right_joystick active\" 6 \"left_trackpad active\" 7 \"right_trackpad active\" 8 \"gyro active\" 9 \"switch active\" } }\n"
 " preset { id 1 name Car group_source_bindings { 0 \"button_diamond active\" 20 \"dpad active\" 2 \"left_trigger active\" 3 \"right_trigger active\"\n"
 "  4 \"joystick active\" 22 \"right_joystick active\" 23 \"left_trackpad active\" 24 \"right_trackpad active\" 21 \"gyro active\" 26 \"switch active\" 25 \"center_trackpad active\" } }\n"
 " preset { id 2 name Aim group_source_bindings { 30 \"button_diamond active\" } }\n"
 " settings { action_set_trigger_cursor_show 2 }\n";

#undef FULL_PRESS
