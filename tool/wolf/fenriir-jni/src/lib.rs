use jni::objects::{JClass, JString};
use jni::sys::jstring;
use jni::JNIEnv;

fn to_java_string(env: &mut JNIEnv, s: &str) -> jstring {
    env.new_string(s)
        .unwrap_or_else(|_| env.new_string("").unwrap())
        .into_raw()
}

#[no_mangle]
pub extern "system" fn Java_com_gametranslator_game_1translator_1ai_WolfUnpacker_unpack(
    mut env: JNIEnv,
    _class: JClass,
    game_dir: JString,
    out_dir: JString,
) -> jstring {
    let game: String = match env.get_string(&game_dir) {
        Ok(s) => s.into(),
        Err(e) => return to_java_string(&mut env, &format!("ERR: invalid game_dir: {e}")),
    };
    let out: String = match env.get_string(&out_dir) {
        Ok(s) => s.into(),
        Err(e) => return to_java_string(&mut env, &format!("ERR: invalid out_dir: {e}")),
    };

    match unpack_impl(&game, &out) {
        Ok(count) => to_java_string(&mut env, &format!("OK:{count}")),
        Err(e) => to_java_string(&mut env, &format!("ERR:{e}")),
    }
}

fn unpack_impl(game_dir: &str, out_dir: &str) -> Result<usize, String> {
    let game = fenriir::game::Game::open(std::path::Path::new(game_dir))
        .map_err(|e| format!("open game: {e}"))?;
    game.extract_all(std::path::Path::new(out_dir), &[])
        .map_err(|e| format!("extract: {e}"))
}
