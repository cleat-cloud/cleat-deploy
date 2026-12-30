defmodule CleatDeployWeb.Api.Contract do
  @moduledoc """
  Canonical JSON keys for `/api/v1` responses.

  This is the single source of truth for the API shape consumed by the `cleat`
  CLI. `priv/api_contract.json` must match this module, and the CLI vendors a
  copy of that file in `test/fixtures/api_contract.json`.
  """

  @resources %{
    "app" => ~w(
      id name slug github_repo branch host port systemd_unit release_path data_dir
      auto_deploy idle_shutdown_enabled indexable units addons runtime runtime_apt_packages
      analytics_inject server inserted_at
    ),
    "app_query" => ~w(app_id slug engine columns rows truncated),
    "analytics_requested" => ~w(app_id slug name host requests),
    "analytics_visited" => ~w(app_id slug name host pageviews),
    "analytics_summary" => ~w(
      app_id slug range pageviews uniques series paths referrers utm
      events funnel landings previous alerts stale
    ),
    "server" => ~w(
      id name host_ip ssh_user ssh_port region provider deploy_mode instance_status
      bundle_id bundle_name cpu_count ram_mb disk_gb monthly_price_usd
      specs_synced_at edge_server_id inserted_at
    ),
    "deployment" => ~w(
      id app_id git_sha git_ref status triggered_by started_at finished_at
      inserted_at updated_at wait_reason
    ),
    "deployment_log" => ~w(
      id app_id git_sha git_ref status triggered_by started_at finished_at
      inserted_at updated_at wait_reason log
    ),
    "env_var" => ~w(key value branch sensitive revealed),
    "log_event" => ~w(
      id app_id server_id deployment_id unit source severity message
      environment fingerprint occurred_at
    ),
    "log_group" => ~w(fingerprint severity count sample last_seen_at),
    "signal_health" => ~w(
      app_id slug name status reasons error_count previous_error_count last_event_at ingest preceding_release
    ),
    "signal_metrics" => ~w(app_id slug range red host series deploy_markers),
    "signal_pages" => ~w(app_id slug range requested visited pageviews uniques),
    "signal_alert" => ~w(
      id app_id slug rule status message channel fired_at acked_at delivered_at
    ),
    "signal_incident" => ~w(app_id slug events),
    "signal_trace" => ~w(trace_id root_name services started_at duration_ms span_count error),
    "signal_span" => ~w(
      trace_id span_id parent_span_id name kind service_name status_code
      start_time_unix_nano duration_ms depth attributes
    ),
    "signal_service_map" => ~w(nodes edges),
    "signal_sampling" => ~w(app_id slug trace_sample_rate exception_sample_rate),
    "signal_trace_detail" => ~w(trace spans service_map logs),
    "signal_issue" => ~w(
      id app_id slug fingerprint status severity sample count
      first_seen_at last_seen_at last_deployment_id source
    ),
    "signal_issue_detail" => ~w(
      id app_id slug fingerprint status severity sample count
      first_seen_at last_seen_at last_deployment_id source events
    ),
    "user" => ~w(id email),
    "tenant" => ~w(id name slug),
    "me" => ~w(user tenant role),
    "token" => ~w(token token_id user tenant)
  }

  def resources, do: @resources

  def keys(resource) when is_binary(resource), do: Map.fetch!(@resources, resource)
end
