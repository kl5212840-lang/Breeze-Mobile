use std::{
    cell::Cell,
    collections::HashSet,
    fs::{self, File, OpenOptions},
    io::{self, BufReader, Read, Write},
    path::{Component, Path, PathBuf},
    rc::Rc,
};

use anyhow::{Context, Result, anyhow, bail};
use flutter_rust_bridge::frb;
use serde_json::Value;

const MAX_ENTRIES: usize = 22_000;
const MAX_MEMBER_BYTES: u64 = 128 * 1024 * 1024;
const MAX_TOTAL_BYTES: u64 = 4 * 1024 * 1024 * 1024;
const MAX_MANIFEST_BYTES: u64 = 8 * 1024 * 1024;

pub struct ComicArchiveDownloadIdentity {
    pub source: String,
    pub comic_id: String,
}

#[frb]
pub async fn probe_comic_archive_download(
    archive_path: String,
) -> Result<Option<ComicArchiveDownloadIdentity>> {
    rquickjs_playground::global_handle()
        .spawn_blocking(move || read_download_identity(Path::new(&archive_path)))
        .await
        .context("comic archive worker failed")?
}

fn read_download_identity(source: &Path) -> Result<Option<ComicArchiveDownloadIdentity>> {
    let metadata = fs::symlink_metadata(source)?;
    if !metadata.is_file() || metadata.len() > MAX_TOTAL_BYTES {
        return Ok(None);
    }
    let mut archive = zip::ZipArchive::new(BufReader::new(File::open(source)?))?;
    if archive.len() > MAX_ENTRIES
        || archive
            .index_for_name("processed_comic_info.json")
            .is_none()
    {
        return Ok(None);
    }
    let Some(index) = archive
        .index_for_name("original_comic_info.json")
        .or_else(|| archive.index_for_name("comic_info.json"))
    else {
        return Ok(None);
    };
    let entry = archive.by_index(index)?;
    if !entry.is_file() || entry.is_symlink() || entry.size() > MAX_MANIFEST_BYTES {
        return Ok(None);
    }
    let mut bytes = Vec::new();
    entry.take(MAX_MANIFEST_BYTES + 1).read_to_end(&mut bytes)?;
    if bytes.len() as u64 > MAX_MANIFEST_BYTES {
        return Ok(None);
    }
    let manifest: Value = serde_json::from_slice(&bytes)?;
    Ok(download_identity(&manifest))
}

fn download_identity(manifest: &Value) -> Option<ComicArchiveDownloadIdentity> {
    let (source, id) = if manifest["scope"] == "downloaded-files-only" {
        manifest["chapters"].as_array()?.first()?;
        (&manifest["source"], &manifest["comicId"])
    } else if manifest["extern"]["version"] == "v2" {
        (&manifest["extern"]["source"], &manifest["comicInfo"]["id"])
    } else {
        return None;
    };
    let source = source.as_str()?.trim();
    let comic_id = match id {
        Value::String(id) => id.trim().to_owned(),
        Value::Number(id) if id.is_i64() || id.is_u64() => id.to_string(),
        _ => return None,
    };
    if source.is_empty() || comic_id.is_empty() {
        return None;
    }
    Some(ComicArchiveDownloadIdentity {
        source: source.to_owned(),
        comic_id,
    })
}

#[frb]
pub async fn extract_comic_archive(archive_path: String, extract_dir: String) -> Result<()> {
    rquickjs_playground::global_handle()
        .spawn_blocking(move || unpack(Path::new(&archive_path), Path::new(&extract_dir)))
        .await
        .context("comic archive worker failed")?
}

// The caller provides a fresh, app-owned directory and discards it on failure.
// Every decoder streams a regular file into the same bounded writer.
fn unpack(source: &Path, destination: &Path) -> Result<()> {
    let metadata = fs::symlink_metadata(source)?;
    if !metadata.is_file() || metadata.len() > MAX_TOTAL_BYTES {
        bail!("invalid comic archive file");
    }
    if !fs::symlink_metadata(destination)?.is_dir() || fs::read_dir(destination)?.next().is_some() {
        bail!("comic archive target must be an empty directory");
    }
    let extension = source
        .extension()
        .and_then(|value| value.to_str())
        .unwrap_or_default()
        .to_ascii_lowercase();
    let mut output = Extraction {
        root: destination,
        files: HashSet::new(),
        count: 0,
        total: Rc::new(Cell::new(0)),
    };
    match extension.as_str() {
        "cbz" | "zip" => {
            let mut archive = zip::ZipArchive::new(BufReader::new(File::open(source)?))?;
            if archive.len() > MAX_ENTRIES {
                bail!("too many comic archive entries");
            }
            for index in 0..archive.len() {
                let mut entry = archive.by_index(index)?;
                if entry.is_symlink() {
                    bail!("comic archive links are unsupported");
                }
                let target = entry.name().to_owned();
                let writer =
                    output.entry(Path::new(&target), entry.is_dir(), Some(entry.size()))?;
                if let Some(mut writer) = writer {
                    io::copy(&mut entry, &mut writer)?;
                }
            }
        }
        "cbt" | "tar" => {
            let mut archive = tar::Archive::new(BufReader::new(File::open(source)?));
            for entry in archive.entries()? {
                let mut entry = entry?;
                let kind = entry.header().entry_type();
                if !kind.is_dir() && !kind.is_file() {
                    bail!("comic archive special entries are unsupported");
                }
                let target = entry.path()?.into_owned();
                if let Some(mut writer) =
                    output.entry(&target, kind.is_dir(), Some(entry.size()))?
                {
                    io::copy(&mut entry, &mut writer)?;
                }
            }
        }
        "cb7" | "7z" => {
            sevenz_rust::decompress_file_with_extract_fn(
                source,
                destination,
                |member, reader, _| {
                    let result = (|| -> Result<()> {
                        if let Some(mut writer) = output.entry(
                            Path::new(member.name()),
                            member.is_directory(),
                            Some(member.size()),
                        )? {
                            io::copy(reader, &mut writer)?;
                        }
                        Ok(())
                    })();
                    result
                        .map(|_| true)
                        .map_err(|error| sevenz_rust::Error::other(error.to_string()))
                },
            )
            .map_err(|error| anyhow!("comic 7z extraction failed: {error}"))?;
        }
        "cbr" | "rar" => {
            let options = rars::ArchiveReadOptions::new()
                .with_max_header_count(MAX_ENTRIES as u64 + 3)
                .with_max_header_bytes(32 * 1024 * 1024)
                .with_max_member_output_bytes(MAX_MEMBER_BYTES)
                .with_max_total_output_bytes(MAX_TOTAL_BYTES)
                .with_rar50_dictionary_size_limit(64 * 1024 * 1024)
                .with_rar50_buffered_decode_limit(8 * 1024 * 1024)
                .with_max_reader_workspace_bytes(192 * 1024 * 1024);
            let archive = rars::ArchiveReader::read_path_with_options(source, options)
                .map_err(|error| anyhow!("invalid comic RAR: {error}"))?;
            archive
                .extract_to_with_options(options, |member| {
                    let relative = rars::entry_relative_path(&member.name)?;
                    let writer = output
                        .entry(&relative, member.is_directory, None)
                        .map_err(io::Error::other)?;
                    match writer {
                        Some(writer) => Ok(Box::new(writer) as Box<dyn Write>),
                        None => Ok(Box::new(io::sink()) as Box<dyn Write>),
                    }
                })
                .map_err(|error| anyhow!("comic RAR extraction failed: {error}"))?;
        }
        _ => bail!("unsupported comic archive"),
    }
    Ok(())
}

struct Extraction<'a> {
    root: &'a Path,
    files: HashSet<String>,
    count: usize,
    total: Rc<Cell<u64>>,
}

impl Extraction<'_> {
    fn entry(
        &mut self,
        raw: &Path,
        directory: bool,
        expected: Option<u64>,
    ) -> Result<Option<BoundedWriter>> {
        self.count += 1;
        let raw_name = raw.to_str().context("invalid comic archive member name")?;
        if raw_name.len() > 1024
            || raw_name.chars().any(|ch| matches!(ch, '\\' | ':' | '\0'))
            || self.count > MAX_ENTRIES
        {
            bail!("invalid comic archive entry");
        }
        let mut relative = PathBuf::new();
        let mut depth = 0;
        for component in raw.components() {
            match component {
                Component::Normal(part) => {
                    relative.push(part);
                    depth += 1;
                }
                Component::CurDir => {}
                _ => bail!("comic archive path escapes the destination"),
            }
        }
        if depth == 0 && directory {
            return Ok(None);
        }
        if depth == 0 || depth > 24 {
            bail!("invalid comic archive path depth");
        }
        if !self.files.insert(relative.to_string_lossy().to_lowercase()) {
            bail!("duplicate comic archive entry");
        }
        let target = self.root.join(relative);
        if directory {
            fs::create_dir_all(target)?;
            return Ok(None);
        }
        if expected.is_some_and(|size| {
            size > MAX_MEMBER_BYTES || size > MAX_TOTAL_BYTES - self.total.get()
        }) {
            bail!("comic archive exceeds extraction quota");
        }
        if let Some(parent) = target.parent() {
            fs::create_dir_all(parent)?;
        }
        let file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(target)?;
        Ok(Some(BoundedWriter {
            writer: file,
            bytes: 0,
            total: self.total.clone(),
        }))
    }
}

struct BoundedWriter {
    writer: File,
    bytes: u64,
    total: Rc<Cell<u64>>,
}

impl Write for BoundedWriter {
    fn write(&mut self, buffer: &[u8]) -> io::Result<usize> {
        let request = buffer.len() as u64;
        if request > MAX_MEMBER_BYTES - self.bytes || request > MAX_TOTAL_BYTES - self.total.get() {
            return Err(io::Error::other("comic archive exceeds extraction quota"));
        }
        let n = self.writer.write(buffer)?;
        self.bytes += n as u64;
        self.total.set(self.total.get() + n as u64);
        Ok(n)
    }

    fn flush(&mut self) -> io::Result<()> {
        self.writer.flush()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    fn fixture(format: &str) -> (PathBuf, PathBuf, PathBuf) {
        let dir = std::env::temp_dir().join(format!(
            "breeze-archive-test-{format}-{}",
            std::process::id(),
        ));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(dir.join("out")).unwrap();
        (
            dir.clone(),
            dir.join(format!("book.{format}")),
            dir.join("out"),
        )
    }

    #[test]
    fn reads_distinct_comic_archive_formats() {
        const NAME: &str = "volume/001.png";
        const PAYLOAD: &[u8] = b"page payload";
        for format in ["cbz", "cbt", "cb7", "cbr"] {
            let (dir, archive, out) = fixture(format);
            let file = File::create(&archive).unwrap();
            match format {
                "cbz" => {
                    let mut writer = zip::ZipWriter::new(file);
                    writer
                        .start_file(NAME, zip::write::SimpleFileOptions::default())
                        .unwrap();
                    writer.write_all(PAYLOAD).unwrap();
                    writer.finish().unwrap();
                }
                "cbt" => {
                    let mut writer = tar::Builder::new(file);
                    let mut header = tar::Header::new_gnu();
                    header.set_size(PAYLOAD.len() as u64);
                    header.set_mode(0o644);
                    header.set_cksum();
                    writer
                        .append_data(&mut header, NAME, Cursor::new(PAYLOAD))
                        .unwrap();
                    writer.finish().unwrap();
                }
                "cb7" => {
                    let mut writer = sevenz_rust::SevenZWriter::new(file).unwrap();
                    let mut entry = sevenz_rust::SevenZArchiveEntry::new();
                    entry.name = NAME.to_owned();
                    entry.has_stream = true;
                    entry.size = PAYLOAD.len() as u64;
                    writer
                        .push_archive_entry(entry, Some(Cursor::new(PAYLOAD)))
                        .unwrap();
                    writer.finish().unwrap();
                }
                "cbr" => write_stored_rar4(file, NAME.as_bytes(), PAYLOAD),
                _ => unreachable!(),
            }
            unpack(&archive, &out).unwrap_or_else(|error| panic!("{format}: {error:#}"));
            assert_eq!(fs::read(out.join(NAME)).unwrap(), PAYLOAD, "{format}");
            fs::remove_dir_all(dir).unwrap();
        }
    }

    #[test]
    fn refuses_zip_paths_outside_the_staging_directory() {
        let (dir, archive, out) = fixture("zip");
        let mut writer = zip::ZipWriter::new(File::create(&archive).unwrap());
        writer
            .start_file("../escaped.txt", zip::write::SimpleFileOptions::default())
            .unwrap();
        writer.write_all(b"x").unwrap();
        writer.finish().unwrap();
        assert!(unpack(&archive, &out).is_err());
        assert!(!dir.join("escaped.txt").exists());
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn reads_breeze_identity_from_zip_metadata_without_extracting_pages() {
        let (dir, archive, out) = fixture("cbz-identity");
        let options = zip::write::SimpleFileOptions::default();
        for (name, manifest) in [
            (
                "comic_info.json",
                r#"{"scope":"downloaded-files-only","source":"source-a","comicId":"17","chapters":[{}]}"#,
            ),
            (
                "original_comic_info.json",
                r#"{"extern":{"version":"v2","source":"source-a"},"comicInfo":{"id":17}}"#,
            ),
        ] {
            let mut writer = zip::ZipWriter::new(File::create(&archive).unwrap());
            writer.start_file(name, options).unwrap();
            writer.write_all(manifest.as_bytes()).unwrap();
            writer
                .start_file("processed_comic_info.json", options)
                .unwrap();
            writer.write_all(b"{}").unwrap();
            writer.start_file("chapter/001.png", options).unwrap();
            writer.write_all(b"page payload").unwrap();
            writer.finish().unwrap();
            let identity = read_download_identity(&archive).unwrap().unwrap();
            assert_eq!((&*identity.source, &*identity.comic_id), ("source-a", "17"));
            assert!(fs::read_dir(&out).unwrap().next().is_none());
        }
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn unrelated_or_oversized_zip_metadata_does_not_match_a_download() {
        let (dir, archive, _) = fixture("zip-manifest");
        let options = zip::write::SimpleFileOptions::default();
        for manifest in [
            br#"{"source":"source-a","comicId":"17"}"#.to_vec(),
            vec![b' '; MAX_MANIFEST_BYTES as usize + 1],
        ] {
            let mut writer = zip::ZipWriter::new(File::create(&archive).unwrap());
            writer.start_file("comic_info.json", options).unwrap();
            writer.write_all(&manifest).unwrap();
            writer
                .start_file("processed_comic_info.json", options)
                .unwrap();
            writer.write_all(b"{}").unwrap();
            writer.finish().unwrap();
            assert!(read_download_identity(&archive).unwrap().is_none());
        }
        fs::remove_dir_all(dir).unwrap();
    }

    // Minimal regular RAR4 file, stored rather than encrypted or compressed.
    // Keep the fixture generated in tests so binaries are not checked in.
    fn write_stored_rar4(mut file: File, name: &[u8], bytes: &[u8]) {
        fn crc32(bytes: &[u8]) -> u32 {
            let mut state = u32::MAX;
            for &byte in bytes {
                state ^= u32::from(byte);
                for _ in 0..8 {
                    if state & 1 != 0 {
                        state = (state >> 1) ^ 0xedb88320;
                    } else {
                        state >>= 1;
                    }
                }
            }
            !state
        }
        fn block(file: &mut File, kind: u8, flags: u16, body: &[u8]) {
            let mut raw = vec![kind];
            raw.extend(flags.to_le_bytes());
            raw.extend(((7 + body.len()) as u16).to_le_bytes());
            raw.extend(body);
            file.write_all(&(crc32(&raw) as u16).to_le_bytes()).unwrap();
            file.write_all(&raw).unwrap();
        }
        file.write_all(b"Rar!\x1a\x07\x00").unwrap();
        block(&mut file, 0x73, 0, &[0; 6]);
        let mut body = Vec::new();
        body.extend((bytes.len() as u32).to_le_bytes()); // pack size
        body.extend((bytes.len() as u32).to_le_bytes()); // unpack size
        body.push(3); // Unix
        body.extend(crc32(bytes).to_le_bytes());
        body.extend([0; 4]); // timestamp omitted
        body.extend([20, 0x30]); // version, stored method
        body.extend((name.len() as u16).to_le_bytes());
        body.extend(0o100644u32.to_le_bytes());
        body.extend(name);
        block(&mut file, 0x74, 0x8000, &body);
        file.write_all(bytes).unwrap();
        block(&mut file, 0x7b, 0, &[]);
    }
}
