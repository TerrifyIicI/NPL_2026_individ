// $&* cargo build --release
// $&* cargo run --release -- --seed 42 --start 0 --end 100000 --prefix 00a --threads 4

use std::env;
use std::thread;
use std::time::Instant;

const FNV_OFFSET_BASIS: u64 = 14695981039346656037;
const FNV_PRIME: u64 = 1099511628211;

/// Compute FNV-1a 64-bit hash
fn fnv1a_hash(data: &[u8]) -> u64 {
    let mut hash = FNV_OFFSET_BASIS;
    for &byte in data {
        hash ^= byte as u64;
        hash = hash.wrapping_mul(FNV_PRIME);
    }
    hash
}

/// Check if hash matches hex prefix (numerically, not by string formatting)
fn prefix_matches(hash: u64, prefix: &str) -> bool {
    if prefix.is_empty() {
        return true;
    }

    let prefix_len = prefix.len();
    if prefix_len > 16 {
        return false;
    }

    // Parse prefix as hex number
    let prefix_val = match u64::from_str_radix(prefix, 16) {
        Ok(v) => v,
        Err(_) => return false,
    };

    // Shift hash right to compare only the top hex digits
    let bits_to_compare = prefix_len * 4;
    let shift = 64 - bits_to_compare;
    let hash_top = hash >> shift;

    hash_top == prefix_val
}

/// Parse command line arguments
fn parse_args() -> Result<(u64, u64, u64, String, usize), String> {
    let args: Vec<String> = env::args().collect();

    let mut seed = None;
    let mut start = None;
    let mut end = None;
    let mut prefix = String::new();
    let mut threads = 1;

    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--seed" => {
                i += 1;
                if i >= args.len() {
                    return Err("Missing value for --seed".to_string());
                }
                seed = Some(args[i].parse().map_err(|_| "Invalid seed")?);
            }
            "--start" => {
                i += 1;
                if i >= args.len() {
                    return Err("Missing value for --start".to_string());
                }
                start = Some(args[i].parse().map_err(|_| "Invalid start")?);
            }
            "--end" => {
                i += 1;
                if i >= args.len() {
                    return Err("Missing value for --end".to_string());
                }
                end = Some(args[i].parse().map_err(|_| "Invalid end")?);
            }
            "--prefix" => {
                i += 1;
                if i >= args.len() {
                    return Err("Missing value for --prefix".to_string());
                }
                prefix = args[i].clone();
                // Validate prefix
                if prefix.len() > 16 {
                    return Err("Prefix too long (max 16 hex chars)".to_string());
                }
                if !prefix.chars().all(|c| c.is_ascii_hexdigit()) {
                    return Err("Invalid prefix (must be hex)".to_string());
                }
            }
            "--threads" => {
                i += 1;
                if i >= args.len() {
                    return Err("Missing value for --threads".to_string());
                }
                threads = args[i].parse().map_err(|_| "Invalid threads")?;
                if threads == 0 {
                    return Err("Threads must be >= 1".to_string());
                }
            }
            _ => return Err(format!("Unknown argument: {}", args[i])),
        }
        i += 1;
    }

    let seed = seed.ok_or("Missing --seed")?;
    let start = start.ok_or("Missing --start")?;
    let end = end.ok_or("Missing --end")?;

    Ok((seed, start, end, prefix, threads))
}

fn main() {
    let (seed, start, end, prefix, num_threads) = match parse_args() {
        Ok(args) => args,
        Err(e) => {
            eprintln!("Error: {}", e);
            std::process::exit(1);
        }
    };

    if start >= end {
        println!("Processed: 0");
        println!("Matches: 0");
        return;
    }

    let range = end - start;
    let start_time = Instant::now();

    // Launch threads using scoped threads
    let results: Vec<(Vec<u64>, u64, Option<(u64, u64)>)> = thread::scope(|s| {
        let mut handles = Vec::new();

        for i in 0..num_threads {
            let prefix = prefix.as_str();
            let handle = s.spawn(move || {
                // Calculate range for this thread using u128 to avoid overflow
                let lo = start + ((i as u128 * range as u128) / num_threads as u128) as u64;
                let hi = start + (((i + 1) as u128 * range as u128) / num_threads as u128) as u64;

                let mut matches = Vec::new();
                let mut min_match: Option<(u64, u64)> = None;

                for nonce in lo..hi {
                    let message = format!("{}:{}", seed, nonce);
                    let hash = fnv1a_hash(message.as_bytes());

                    if prefix_matches(hash, &prefix) {
                        matches.push(nonce);

                        match min_match {
                            None => min_match = Some((nonce, hash)),
                            Some((min_nonce, _)) if nonce < min_nonce => {
                                min_match = Some((nonce, hash));
                            }
                            _ => {}
                        }
                    }
                }

                let processed = hi - lo;
                (matches, processed, min_match)
            });

            handles.push(handle);
        }

        // Collect results from all threads
        handles.into_iter().map(|h| h.join().unwrap()).collect()
    });

    let elapsed = start_time.elapsed();

    // Aggregate results
    let mut total_processed = 0u64;
    let mut total_matches = 0usize;
    let mut global_min: Option<(u64, u64)> = None;

    for (matches, processed, min_match) in results {
        total_processed += processed;
        total_matches += matches.len();

        if let Some((nonce, hash)) = min_match {
            match global_min {
                None => global_min = Some((nonce, hash)),
                Some((min_nonce, _)) if nonce < min_nonce => {
                    global_min = Some((nonce, hash));
                }
                _ => {}
            }
        }
    }

    println!("Processed: {}", total_processed);
    println!("Matches: {}", total_matches);

    if let Some((nonce, hash)) = global_min {
        println!("Min nonce: {}", nonce);
        println!("Min hash: {:016x}", hash);
    }

    println!("Time: {:.3}s", elapsed.as_secs_f64());
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_fnv1a_empty() {
        let hash = fnv1a_hash(b"");
        assert_eq!(hash, 0xcbf29ce484222325);
    }

    #[test]
    fn test_fnv1a_a() {
        let hash = fnv1a_hash(b"a");
        assert_eq!(hash, 0xaf63dc4c8601ec8c);
    }

    #[test]
    fn test_fnv1a_foobar() {
        let hash = fnv1a_hash(b"foobar");
        assert_eq!(hash, 0x85944171f73967e8);
    }

    #[test]
    fn test_prefix_empty() {
        assert!(prefix_matches(0x1234567890abcdef, ""));
    }

    #[test]
    fn test_prefix_match() {
        assert!(prefix_matches(0x00a123456789abcd, "00a"));
        assert!(!prefix_matches(0x100a23456789abcd, "00a"));
    }

    #[test]
    fn test_prefix_full() {
        assert!(prefix_matches(0x1234567890abcdef, "1234567890abcdef"));
        assert!(!prefix_matches(0x1234567890abcdef, "1234567890abcdee"));
    }
}
