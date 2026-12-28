//! Turns a GLSL 4.50 fragment shader into WGSL with naga, the wgpu project's shader translator.
//!
//! The page calls `room` for memory, writes the shader's text there as UTF-8, and calls `translate`.
//! The answer is the WGSL, or what is wrong with the shader. `answer` and `answer_length` say where it is.

use naga::back::wgsl;
use naga::front::glsl;
use naga::valid::{Capabilities, ValidationFlags, Validator};
use std::cell::RefCell;

thread_local! {
    static ANSWER: RefCell<String> = const { RefCell::new(String::new()) };
}

fn wgsl_of(source: &str) -> Result<String, String> {
    let module = glsl::Frontend::default()
        .parse(&glsl::Options::from(naga::ShaderStage::Fragment), source)
        .map_err(|problem| problem.emit_to_string(source))?;
    let info = Validator::new(ValidationFlags::all(), Capabilities::empty())
        .validate(&module)
        .map_err(|problem| problem.emit_to_string(source))?;
    wgsl::write_string(&module, &info, wgsl::WriterFlags::empty()).map_err(|problem| problem.to_string())
}

/// Memory for `length` bytes of shader text. `translate` takes it back.
#[no_mangle]
pub extern "C" fn room(length: usize) -> *mut u8 {
    let mut bytes = Vec::<u8>::with_capacity(length.max(1));
    let at = bytes.as_mut_ptr();
    std::mem::forget(bytes);
    at
}

/// - Returns: 1 when the answer is WGSL, 0 when it says what is wrong.
///
/// # Safety
/// `at` must come from `room(length)` and hold `length` bytes.
#[no_mangle]
pub unsafe extern "C" fn translate(at: *mut u8, length: usize) -> u32 {
    let bytes = Vec::from_raw_parts(at, length, length.max(1));
    let made = match String::from_utf8(bytes) {
        Ok(source) => wgsl_of(&source),
        Err(_) => Err("The shader's text is not UTF-8.".to_string()),
    };
    let is_wgsl = made.is_ok();
    ANSWER.with(|answer| *answer.borrow_mut() = made.unwrap_or_else(|problem| problem));
    is_wgsl as u32
}

#[no_mangle]
pub extern "C" fn answer() -> *const u8 {
    ANSWER.with(|answer| answer.borrow().as_ptr())
}

#[no_mangle]
pub extern "C" fn answer_length() -> usize {
    ANSWER.with(|answer| answer.borrow().len())
}
