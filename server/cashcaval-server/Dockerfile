# Cashcaval's server (cashcaval.cvjd.me/api). The build compiles it to one native binary; the image holds
# that binary and the Dart runtime's minimal files (libc and the CA certificates) and nothing else.
# docs/google-cloud-setup.md §6 describes it.
FROM dart:3.14 AS build
WORKDIR /app
COPY pubspec.yaml pubspec.lock ./
RUN dart pub get
COPY bin/ bin/
COPY lib/ lib/
RUN dart compile exe bin/server.dart -o /app/cashcaval-server

# `docker build --target test` runs the tests.
FROM build AS test
COPY test/ test/
RUN dart test

FROM scratch
LABEL org.opencontainers.image.source="https://github.com/axnsan12/Cashcaval" \
      org.opencontainers.image.description="Cashcaval's server behind cashcaval.cvjd.me/api"
COPY --from=build /runtime/ /
COPY --from=build /app/cashcaval-server /cashcaval-server
USER 65532:65532
EXPOSE 8081
HEALTHCHECK --interval=1m --timeout=5s --start-period=10s --start-interval=1s \
  CMD ["/cashcaval-server", "--health"]
ENTRYPOINT ["/cashcaval-server"]
