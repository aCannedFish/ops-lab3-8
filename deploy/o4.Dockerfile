FROM scratch
COPY bin/enrolld /enrolld
ENTRYPOINT ["/enrolld"]
