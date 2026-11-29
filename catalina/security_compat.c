#include <CoreFoundation/CFArray.h>
#include <Security/SecTrust.h>

// Go's crypto/x509 owns the evaluated SecTrust while it reads the chain.
// The array retains the certificates in leaf-to-root order for the caller.
CFArrayRef SecTrustCopyCertificateChain(SecTrustRef trust) {
  if (!trust)
    return NULL;
  CFIndex count = SecTrustGetCertificateCount(trust);
  if (count <= 0)
    return NULL;

  CFMutableArrayRef chain =
      CFArrayCreateMutable(NULL, count, &kCFTypeArrayCallBacks);
  if (!chain)
    return NULL;
  for (CFIndex i = 0; i < count; ++i) {
    SecCertificateRef cert = SecTrustGetCertificateAtIndex(trust, i);
    if (!cert) {
      CFRelease(chain);
      return NULL;
    }
    CFArrayAppendValue(chain, cert);
  }
  return chain;
}
