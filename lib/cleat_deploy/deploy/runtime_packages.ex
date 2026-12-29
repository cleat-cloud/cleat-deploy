defmodule CleatDeploy.Deploy.RuntimePackages do
  @moduledoc false

  alias CleatDeploy.Apps.App

  @manifests [
    ".cleat_deploy/runtime-packages",
    ".phoenix_paas/runtime-packages"
  ]
  @post_installs [
    ".cleat_deploy/post-install.sh",
    ".phoenix_paas/post-install.sh"
  ]

  @rapid_tools_post_install [
    "if [[ -f /etc/ImageMagick-6/policy.xml ]]; then",
    ~s(sed -i 's/<policy domain="coder" rights="none" pattern="PDF"/<policy domain="coder" rights="read|write" pattern="PDF"/' /etc/ImageMagick-6/policy.xml || true),
    "fi"
  ]

  @slug_profiles %{
    "rapid-tools" => %{
      packages: ~w(ffmpeg imagemagick ghostscript zip unzip),
      post_install: @rapid_tools_post_install
    }
  }

  def resolve(%App{} = app, repo_path \\ nil) do
    packages =
      (slug_packages(app.slug) ++
         List.wrap(app.runtime_apt_packages) ++ from_repo_manifest(repo_path))
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    post_install =
      (slug_post_install(app.slug) ++ from_repo_post_install(repo_path))
      |> Enum.reject(&(&1 == ""))

    %{packages: packages, post_install: post_install}
  end

  @doc """
  Shell snippet shared by every runtime build script: apt packages first, then
  the repo post-install steps. Callers insert it after their `log` helper so
  failures stop the deploy (`set -euo pipefail` is already on).
  """
  def install_script(%{packages: packages, post_install: steps}) do
    packages_script(packages) <> post_install_script(steps)
  end

  def install_script(_), do: ""

  defp packages_script([]), do: ""

  defp packages_script(packages) do
    """
    log "Installing runtime packages: #{Enum.join(packages, " ")}"
    sudo DEBIAN_FRONTEND=noninteractive apt-get update
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y #{Enum.join(packages, " ")}
    """
  end

  defp post_install_script([]), do: ""
  defp post_install_script(steps), do: Enum.map_join(steps, "\n", & &1) <> "\n"

  defp slug_packages(slug), do: Map.get(@slug_profiles, slug, %{}) |> Map.get(:packages, [])

  defp slug_post_install(slug),
    do: Map.get(@slug_profiles, slug, %{}) |> Map.get(:post_install, [])

  defp from_repo_manifest(nil), do: []

  defp from_repo_manifest(repo_path) do
    case first_existing(repo_path, @manifests) do
      nil -> []
      path -> path |> File.read!() |> parse_lines()
    end
  end

  defp from_repo_post_install(nil), do: []

  defp from_repo_post_install(repo_path) do
    case first_existing(repo_path, @post_installs) do
      nil -> []
      path -> path |> File.read!() |> String.split("\n", trim: false)
    end
  end

  defp first_existing(repo_path, relatives) do
    Enum.find_value(relatives, fn relative ->
      path = Path.join(repo_path, relative)
      if File.exists?(path), do: path
    end)
  end

  defp parse_lines(content) do
    content
    |> String.split(~r/[\r\n]+/, trim: true)
    |> Enum.flat_map(&String.split(&1, ~r/\s+/, trim: true))
    |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "#")))
  end
end
