#!/usr/bin/env bash

set -e

base_dir=$(readlink -nf $(dirname $0)/../..)
source $base_dir/lib/prelude_config.bash

# NVIDIA + CUDA libraries require a larger disk image than the default 1225 MiB
image_create_disk_size=16384
persist_value image_create_disk_size
