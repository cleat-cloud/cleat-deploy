defmodule CleatDeploy.Analytics.Hosts do
  @moduledoc false
  import Ecto.Query
  alias CleatDeploy.Apps.App
  alias CleatDeploy.Repo

  def payload(server_id) when is_integer(server_id) do
    from(a in App,
      where: a.server_id == ^server_id and a.analytics_inject == true,
      select: {a.host, a.slug, a.port, a.analytics_ignore_prefixes}
    )
    |> Repo.all()
    |> Enum.flat_map(fn {host, slug, port, prefixes} ->
      value =
        %{"slug" => slug, "upstream" => "127.0.0.1:#{port}"}
        |> maybe_put_prefixes(App.ignore_prefixes(prefixes))

      host
      |> host_aliases()
      |> Enum.map(&{&1, value})
    end)
    |> Map.new()
  end

  defp maybe_put_prefixes(value, []), do: value

  defp maybe_put_prefixes(value, prefixes) do
    Map.put(value, "ignore_prefixes", prefixes)
  end

  defp host_aliases(host) when is_binary(host) do
    host
    |> String.split(",")
    |> Enum.map(&normalize_host/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp normalize_host(host) when is_binary(host) do
    host
    |> String.trim()
    |> String.downcase()
    |> String.replace_prefix("http://", "")
    |> String.replace_prefix("https://", "")
    |> String.split(":")
    |> hd()
  end
end
