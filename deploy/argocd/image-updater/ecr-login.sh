#!/bin/sh
set -eu

password=$(aws ecr get-login-password --region "${AWS_REGION:?AWS_REGION is required}")
printf 'AWS:%s\n' "$password"
