# make demo       synthetic data, own database (port 5433), results in outputs/demo
# make demo-down  remove the demo database
# make full       real Kaggle data in data/raw, password in .env
# Use your own Python instead of .venv:  make demo PY=python3

SHELL     := /bin/bash
PY        ?= .venv/bin/python
DEMO_PORT ?= 5433
DB_PORT   ?= 5432

# Only build .venv when it is the Python in use; a stamp file marks it complete.
VENV := $(if $(filter .venv/bin/python,$(PY)),.venv/.ready)
# Jupyter kernels start "python" from PATH, so put the venv first or the kernel uses another Python.
KERNEL_PATH := $(if $(VENV),PATH="$(CURDIR)/.venv/bin:$(PATH)")
# joblib warns (with a local path) when it cannot count physical cores; tell it instead.
export LOKY_MAX_CPU_COUNT ?= $(shell nproc 2>/dev/null || echo 2)
# Keep packages from the host (e.g. a sourced ROS setup) out of the run.
unexport PYTHONPATH

ANALYSIS  := $(sort $(notdir $(wildcard sql/2*.sql)))
BUILD_SQL := 10_quality_checks.sql $(ANALYSIS) 30_indexes.sql 31_mv_store_daily_sales.sql 40_test_table.sql 41_features_view.sql

# The demo project name is fixed, so "down -v" can never reach the real volume.
DEMO_ENV := POSTGRES_PASSWORD=demo DB_PORT=$(DEMO_PORT) DATA_DIR=./data/sample OUT_DIR=outputs/demo
DEMO_DC  := $(DEMO_ENV) docker compose -p grocery-demo
FULL_ENV := DB_PORT=$(DB_PORT) DATA_DIR=./data/raw OUT_DIR=outputs
FULL_DC  := $(FULL_ENV) docker compose

PSQL = exec -T db psql -U grocery -d grocery -v ON_ERROR_STOP=1 -P pager=off
CSVS := stores train test transactions oil holidays_events sample_submission

.PHONY: help demo demo-down full check-full
help:
	@sed -n '1,4s/^# //p' Makefile

.venv/.ready: requirements.txt
	python3 -m venv .venv
	.venv/bin/pip install -q -r requirements.txt
	@touch $@

# $(1) = compose command. Stops at the first SQL error.
define run_sql
	@set -e; for f in $(BUILD_SQL); do echo "=== $$f"; $(1) $(PSQL) -f /sql/$$f </dev/null; done
endef

# $(1) = compose command, $(2) = environment, $(3) = output dir.
# forecast_errors depends on forecast_results, which the notebook replaces.
define train_and_monitor
	@mkdir -p $(3)
	@$(1) $(PSQL) -q -c 'DROP VIEW IF EXISTS forecast_errors' </dev/null
	$(2) $(KERNEL_PATH) $(PY) -m jupyter nbconvert --to notebook --execute --output-dir $(3) --output forecast_run.ipynb notebooks/forecast.ipynb
	@$(1) $(PSQL) -f /sql/50_monitoring.sql </dev/null
endef

demo: $(VENV)
	$(PY) scripts/make_sample_data.py
	@$(DEMO_DC) down -v --remove-orphans
	$(DEMO_DC) up -d --wait
	@$(DEMO_DC) $(PSQL) -1 -f /sql/01_schema.sql -f /sql/02_load.sql </dev/null
	$(call run_sql,$(DEMO_DC))
	$(call train_and_monitor,$(DEMO_DC),$(DEMO_ENV),outputs/demo)
	@echo
	@echo "DEMO OK. All numbers above come from SYNTHETIC data; see README for real results."
	@echo "Results: outputs/demo/   Database: localhost:$(DEMO_PORT)   Remove it: make demo-down"

demo-down:
	$(DEMO_DC) down -v --remove-orphans

check-full:
	@test -f .env || { echo "Missing .env: run 'cp .env.example .env' and set a password"; exit 1; }
	@for f in $(CSVS); do test -f data/raw/$$f.csv || { echo "Missing data/raw/$$f.csv (see README, How to run)"; exit 1; }; done

# Schema and load run in one transaction, so an existing sales table means a finished load.
full: check-full $(VENV)
	$(FULL_DC) up -d --wait
	@set -e; found=$$($(FULL_DC) $(PSQL) -Atc "SELECT to_regclass('public.sales') IS NOT NULL" </dev/null); \
	if [ "$$found" = t ]; then echo "Data already loaded: keeping existing tables"; \
	else $(FULL_DC) $(PSQL) -1 -f /sql/01_schema.sql -f /sql/02_load.sql </dev/null; fi
	$(call run_sql,$(FULL_DC))
	$(call train_and_monitor,$(FULL_DC),$(FULL_ENV),outputs)
