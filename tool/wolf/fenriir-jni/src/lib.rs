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

/// Rebuilds one `.wolf` archive from its loose unpacked tree.
///
/// Every archive entry whose name has a loose counterpart under `loose_dir`
/// is replaced with that file's bytes; all other entries, the header, the
/// crypt version and the per-entry compression options come straight from
/// the source archive, so an untouched archive rebuilds byte-for-byte.
///
/// The result is written to `out_path` through a temp file and verified by
/// reopening it and reading every replaced entry back.
#[no_mangle]
pub extern "system" fn Java_com_gametranslator_game_1translator_1ai_WolfUnpacker_repack(
    mut env: JNIEnv,
    _class: JClass,
    archive_path: JString,
    loose_dir: JString,
    out_path: JString,
) -> jstring {
    let archive: String = match env.get_string(&archive_path) {
        Ok(s) => s.into(),
        Err(e) => return to_java_string(&mut env, &format!("ERR: invalid archive_path: {e}")),
    };
    let loose: String = match env.get_string(&loose_dir) {
        Ok(s) => s.into(),
        Err(e) => return to_java_string(&mut env, &format!("ERR: invalid loose_dir: {e}")),
    };
    let out: String = match env.get_string(&out_path) {
        Ok(s) => s.into(),
        Err(e) => return to_java_string(&mut env, &format!("ERR: invalid out_path: {e}")),
    };

    match repack_impl(&archive, &loose, &out) {
        Ok(count) => to_java_string(&mut env, &format!("OK:{count}")),
        Err(e) => to_java_string(&mut env, &format!("ERR:{e}")),
    }
}

fn repack_impl(archive_path: &str, loose_dir: &str, out_path: &str) -> Result<usize, String> {
    use std::path::Path;

    let bytes = std::fs::read(archive_path).map_err(|e| format!("read archive: {e}"))?;
    let (archive, _detected) =
        fenriir::dxa::detect::open(&bytes, &[]).map_err(|e| format!("open archive: {e}"))?;
    let code_page = archive.char_code_format();
    let loose_root = Path::new(loose_dir);
    let mut builder = archive.rebuild().map_err(|e| format!("rebuild: {e}"))?;

    let mut replaced: Vec<(Vec<u8>, Vec<u8>)> = Vec::new();
    for entry in archive.entries() {
        let name = fenriir::game::entry_name(&entry.path, code_page);
        let candidate = loose_root.join(&name);
        if !candidate.is_file() {
            continue;
        }
        let data = std::fs::read(&candidate).map_err(|e| format!("read loose {name}: {e}"))?;
        if builder.replace(&entry.path, data.clone()) {
            replaced.push((entry.path.clone(), data));
        }
    }

    let built = builder.finish().map_err(|e| format!("finish: {e}"))?;

    // Verify by reopening: every replaced entry must read back as the loose bytes.
    {
        let (check, _) =
            fenriir::dxa::detect::open(&built, &[]).map_err(|e| format!("verify open: {e}"))?;
        for (path, expected) in &replaced {
            let entry = check
                .entries()
                .iter()
                .find(|e| &e.path == path)
                .ok_or_else(|| {
                    format!(
                        "verify: entry missing after rebuild: {}",
                        String::from_utf8_lossy(path)
                    )
                })?;
            let actual = check
                .read(entry)
                .map_err(|e| format!("verify read {}: {e}", String::from_utf8_lossy(path)))?;
            if &actual != expected {
                return Err(format!(
                    "verify: content mismatch for {}",
                    String::from_utf8_lossy(path)
                ));
            }
        }
    }

    let tmp = format!("{out_path}.tmp");
    std::fs::write(&tmp, &built).map_err(|e| format!("write temp: {e}"))?;
    std::fs::rename(&tmp, out_path).map_err(|e| format!("rename: {e}"))?;
    Ok(replaced.len())
}
