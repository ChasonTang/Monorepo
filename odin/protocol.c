/* odin/protocol.c — RFC-001 codec implementation. */

#include "odin/protocol.h"

#include <assert.h>
#include <stddef.h>
#include <stdint.h>

static void write_u16_be(uint8_t *bytes, uint16_t value) {
  bytes[0] = (uint8_t)((unsigned)value >> 8u);
  bytes[1] = (uint8_t)value;
}

static uint16_t read_u16_be(const uint8_t *bytes) {
  return (uint16_t)(((unsigned)bytes[0] << 8u) | bytes[1]);
}

void odin_proto_encode_connect_resp(uint16_t error_code,
                                    odin_proto_connect_resp_frame_t *out) {
  assert(out != NULL);

  out->bytes[0] = ODIN_PROTO_VERSION_V1;
  out->bytes[1] = ODIN_PROTO_FRAME_CONNECT_RESP;
  write_u16_be(&out->bytes[2], error_code);
}

odin_proto_status_t odin_proto_decode_connect_resp(const uint8_t *buf, size_t n,
                                                   size_t *out_consumed,
                                                   uint16_t *out_error_code) {
  assert(buf != NULL);
  assert(out_consumed != NULL);
  assert(out_error_code != NULL);

  if (n < 1) {
    return ODIN_PROTO_NEED_MORE;
  }
  if (buf[0] != ODIN_PROTO_VERSION_V1) {
    return ODIN_PROTO_ERR_BAD_VERSION;
  }
  if (n < 2) {
    return ODIN_PROTO_NEED_MORE;
  }
  if (buf[1] != ODIN_PROTO_FRAME_CONNECT_RESP) {
    return ODIN_PROTO_ERR_BAD_FRAME_TYPE;
  }
  if (n < ODIN_PROTO_CONNECT_RESP_SIZE) {
    return ODIN_PROTO_NEED_MORE;
  }

  *out_error_code = read_u16_be(&buf[2]);
  *out_consumed = ODIN_PROTO_CONNECT_RESP_SIZE;
  return ODIN_PROTO_OK;
}

odin_proto_status_t odin_proto_encode_connect_req(const char *host,
                                                  size_t host_len,
                                                  uint16_t port,
                                                  odin_proto_iov_t out_iov[3],
                                                  uint8_t scratch_header[3],
                                                  uint8_t scratch_port[2]) {
  assert(host != NULL);
  assert(out_iov != NULL);
  assert(scratch_header != NULL);
  assert(scratch_port != NULL);

  if (host_len < 1 || host_len > ODIN_PROTO_HOST_MAX) {
    return ODIN_PROTO_ERR_HOST_LEN_INVALID;
  }

  scratch_header[0] = ODIN_PROTO_VERSION_V1;
  scratch_header[1] = ODIN_PROTO_FRAME_CONNECT_REQ;
  scratch_header[2] = (uint8_t)host_len;
  write_u16_be(scratch_port, port);

  out_iov[0].base = scratch_header;
  out_iov[0].len = 3;
  out_iov[1].base = host;
  out_iov[1].len = host_len;
  out_iov[2].base = scratch_port;
  out_iov[2].len = 2;
  return ODIN_PROTO_OK;
}

odin_proto_status_t
odin_proto_decode_connect_req(const uint8_t *buf, size_t n,
                              size_t *out_consumed,
                              odin_proto_connect_req_view_t *out) {
  assert(buf != NULL);
  assert(out_consumed != NULL);
  assert(out != NULL);

  if (n < 1) {
    return ODIN_PROTO_NEED_MORE;
  }
  if (buf[0] != ODIN_PROTO_VERSION_V1) {
    return ODIN_PROTO_ERR_BAD_VERSION;
  }
  if (n < 2) {
    return ODIN_PROTO_NEED_MORE;
  }
  if (buf[1] != ODIN_PROTO_FRAME_CONNECT_REQ) {
    return ODIN_PROTO_ERR_BAD_FRAME_TYPE;
  }
  if (n < 3) {
    return ODIN_PROTO_NEED_MORE;
  }
  const uint8_t host_len = buf[2];
  if (host_len < 1) {
    return ODIN_PROTO_ERR_HOST_LEN_INVALID;
  }
  const size_t total = (size_t)5 + (size_t)host_len;
  if (n < total) {
    return ODIN_PROTO_NEED_MORE;
  }

  out->host_off = 3;
  out->host_len = host_len;
  out->port = read_u16_be(&buf[3 + host_len]);
  *out_consumed = total;
  return ODIN_PROTO_OK;
}
