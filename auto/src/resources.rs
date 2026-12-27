use std::{io, ptr};
use windows_sys::Win32::Storage::Compression::{
    COMPRESS_ALGORITHM_LZMS, CloseDecompressor, CreateDecompressor, Decompress,
};

/// Only used for embedded assets. Output size comes from the build, never from untrusted data.
pub fn unpack(data: &[u8], len: usize) -> io::Result<Vec<u8>> {
    let mut buffer = vec![0; len];
    let mut written = 0;
    let mut handle = ptr::null_mut();
    // SAFETY: both slices live through the synchronous call and their byte lengths
    // are passed unchanged. Each successful Create is paired with exactly one Close.
    unsafe {
        if CreateDecompressor(COMPRESS_ALGORITHM_LZMS, ptr::null(), &mut handle) == 0 {
            return Err(io::Error::last_os_error());
        }
        let ok = Decompress(
            handle, data.as_ptr().cast(), data.len(),
            buffer.as_mut_ptr().cast(), buffer.len(), &mut written,
        );
        CloseDecompressor(handle);
        if ok == 0 || written != len {
            return Err(io::Error::other("Ошибка распаковки встроенного интерфейса."));
        }
    }
    Ok(buffer)
}
