defmodule CleatDeployWeb.AnalyticsLive.Table do
  @moduledoc false

  alias CleatDeploy.Apps.App

  @runtimes [
    {"all", "All"},
    {"phoenix", "Elixir"},
    {"golang", "Go"},
    {"node", "JavaScript"},
    {"rails", "Ruby"},
    {"rust", "Rust"},
    {"gleam", "Gleam"},
    {"python", "Python"},
    {"static", "Static"}
  ]

  @runtime_values Enum.map(@runtimes, &elem(&1, 0)) -- ["all"]
  @numeric_sort_fields [:pageviews, :uniques]

  def runtimes, do: @runtimes

  def parse_runtime(runtime) when runtime in @runtime_values, do: runtime
  def parse_runtime(_runtime), do: "all"

  def parse_query(query) when is_binary(query), do: String.trim(query)
  def parse_query(_query), do: ""

  def parse_sort("name"), do: :name
  def parse_sort("host"), do: :host
  def parse_sort("language"), do: :language
  def parse_sort("pageviews"), do: :pageviews
  def parse_sort("uniques"), do: :uniques
  def parse_sort("status"), do: :status
  def parse_sort(_field), do: :pageviews

  def default_dir(field) when field in @numeric_sort_fields, do: :desc
  def default_dir(_field), do: :asc

  def toggle_dir(:asc), do: :desc
  def toggle_dir(_dir), do: :asc

  def filter(rows, query, runtime) do
    needle = String.downcase(query)

    rows
    |> Enum.filter(&matches_runtime?(&1, runtime))
    |> Enum.filter(&matches_query?(&1, needle))
  end

  def sort(rows, field, dir) do
    sorted = Enum.sort_by(rows, &sort_value(&1, field))
    if dir == :desc, do: Enum.reverse(sorted), else: sorted
  end

  def totals(rows) do
    %{
      pageviews: rows |> Enum.map(& &1.pageviews) |> Enum.sum(),
      uniques: rows |> Enum.map(& &1.uniques) |> Enum.sum(),
      measuring: Enum.count(rows, & &1.measuring?),
      apps: length(rows)
    }
  end

  defp matches_runtime?(_row, "all"), do: true
  defp matches_runtime?(row, runtime), do: row.app.runtime == runtime

  defp matches_query?(_row, ""), do: true

  defp matches_query?(row, needle) do
    haystack = [row.app.name, row.app.slug, row.app.host] |> Enum.join(" ") |> String.downcase()
    String.contains?(haystack, needle)
  end

  defp sort_value(row, :name), do: String.downcase(row.app.name || "")
  defp sort_value(row, :host), do: String.downcase(row.app.host || "")
  defp sort_value(row, :language), do: String.downcase(App.main_language(row.app))
  defp sort_value(row, :pageviews), do: row.pageviews
  defp sort_value(row, :uniques), do: row.uniques
  defp sort_value(row, :status), do: if(row.measuring?, do: 0, else: 1)
end
