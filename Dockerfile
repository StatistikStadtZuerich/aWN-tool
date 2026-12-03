# ========= Build argument =========
ARG R_VERSION
# ARG HTTP_PROXY works implicitly, not required

# multi-stage build

# =========================
# Stage 1: Build + Test
# =========================
FROM rocker/geospatial:${R_VERSION} AS builder

# force renv to physically store packages rather than only using symlinks
# that way they can be copied for the runtime stage
ENV RENV_CONFIG_CACHE_SYMLINKS=FALSE

# avoid posit package manager, as this connection fails in pipeline with proxy
ENV RENV_CONFIG_REPOS_OVERRIDE=https://cloud.r-project.org

# curl is needed for some dependencies to be installed from 
# the GitLab Pipeline
RUN apt-get update && apt-get install -y --no-install-recommends curl && rm -rf /var/lib/apt/lists/*

# Must be root so pak can install system dependencies
# not strictly necessary as by default we are root
USER root

# only needed for local build in WSL (pass as build arg!)
# ARG HTTP_PROXY
# ENV http_proxy=${HTTP_PROXY}
# ENV https_proxy=${HTTP_PROXY}
# ENV HTTPS_PROXY=${HTTP_PROXY}

WORKDIR /app

# Copy only lockfile first (better caching)
COPY renv.lock renv.lock
COPY .Rprofile .Rprofile
COPY renv/activate.R renv/activate.R
COPY renv/settings.json renv/settings.json

# Install pak and renv
RUN R -e "renv::restore(packages = c('pak','renv'))"

# Install R packages from lockfile
RUN R -e "renv::restore()"

ARG PKG_TARBALL
COPY ${PKG_TARBALL} pkg.tar.gz

# build image but to the renv library path
# then create folder with fixed name and copy all installed
# packages in there so we can use the fixed path to copy from in the next stage below
# only take last line from renv::path$library() as otherwise we have half of a renv message included as well
# only copy packages that are actual dependencies of the app and that are not part of base R (e.g. utils etc.)
# extract package name from tarball, this assumes we have first the package name then an underscore
RUN PKG_NAME="${PKG_TARBALL%%_*}" && \
    LIBPATH=$(R --no-save --no-restore -s -e 'cat(renv::paths$library())' | tail -n1) && \
    R CMD INSTALL --library="$LIBPATH" pkg.tar.gz && \
    mkdir -p /build/output && \
    cp -RL "$LIBPATH"/* /build/output/

# =========================
# Stage 2: Runtime
# =========================
FROM rocker/r-ver:${R_VERSION} AS runtime

# remove some build tools etc.
RUN apt-get purge -y gcc g++ gfortran libc6-dev linux-libc-dev \    
    && rm -rf /var/lib/apt/lists/*

# this system dependency is needed at runtime (Websocket interaction)
RUN apt-get update && apt-get install -y --no-install-recommends \
    libuv1 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

# Use non-root user for runtime
RUN useradd --create-home --shell /bin/bash shinyuser
USER shinyuser

# Copy installed R packages from builder
COPY --from=builder /build/output/ /usr/local/lib/R/site-library

EXPOSE 3838

CMD R -q -e "options(shiny.port=3838, shiny.host='0.0.0.0'); library(awn); run_app()"

