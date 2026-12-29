defmodule CleatDeploy.Repo.Migrations.AddAnalyticsIgnorePrefixesToApps do
  use Ecto.Migration

  def change do
    alter table(:apps) do
      add :analytics_ignore_prefixes, :string, null: false, default: ""
    end
  end
end
