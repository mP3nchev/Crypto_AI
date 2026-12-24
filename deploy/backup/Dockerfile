# Backup, restore and first-start tools. Same base as the database, so the server stores those layers once.
# Build context: repository root.
FROM alpine:3.21 AS tools
ADD --checksum=sha256:ab9fa5877cee91c64fdfd61a27028a458cf618b39259e5c371dc2ec34a12e415 https://github.com/rclone/rclone/releases/download/v1.71.2/rclone-v1.71.2-linux-amd64.zip /t/rclone.zip
ADD --checksum=sha256:bdc69c09cbdd6cf8b1f333d372a1f58247b3a33146406333e30c0f26e8f51377 https://github.com/FiloSottile/age/releases/download/v1.3.1/age-v1.3.1-linux-amd64.tar.gz /t/age.tar.gz
RUN cd /t && unzip -qj rclone.zip '*/rclone' && tar -xzf age.tar.gz --strip-components=1 age/age age/age-keygen && chmod 0755 rclone age age-keygen

FROM postgres:17-bookworm@sha256:b05ed042e6779f57c6a9b67eb475035c254a7ac8b6dfb1280491aa5bd83da3b8
COPY --from=tools /t/rclone /t/age /t/age-keygen /usr/local/bin/
# The base image has no list of trusted authorities, and without it rclone refuses every HTTPS connection.
COPY --from=tools /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --chmod=0755 backup/ /opt/backup/
RUN install -d -o 999 -g 999 -m 0700 /state && install -d -o 999 -g 999 -m 0755 /status
USER 999:999
ENTRYPOINT []
CMD ["/opt/backup/service.sh"]
