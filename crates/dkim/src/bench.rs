use crate::canonicalization::Type;
use crate::hash::{compute_body_hash, HashAlgo, HashImpl, LimitHasher};
use crate::{DKIMError, ParsedEmail};

pub fn body_hash(email: &ParsedEmail<'_>) -> Result<String, DKIMError> {
    compute_body_hash(Type::Relaxed, None, HashAlgo::RsaSha256, email)
}

pub fn canonicalize_body(email: &ParsedEmail<'_>) -> Vec<u8> {
    let mut hasher = LimitHasher {
        limit: usize::MAX,
        hashed: 0,
        hasher: HashImpl::copy_data(),
    };
    Type::Relaxed.canon_body(email.get_body().as_bytes(), &mut hasher);
    hasher.finalize_bytes()
}

pub fn sha256_body(email: &ParsedEmail<'_>) -> Vec<u8> {
    let mut hasher = HashImpl::from_algo(HashAlgo::RsaSha256);
    hasher.hash(email.get_body().as_bytes());
    hasher.finalize_bytes()
}
