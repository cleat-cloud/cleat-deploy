defmodule CleatDeploy.Repo.Migrations.AddTermuxFieldsToServers do
  use Ecto.Migration

  def change do
    alter table(:servers) do
      add :ssh_port, :integer, null: false, default: 22
      add :edge_server_id, references(:servers, on_delete: :restrict)
      add :device_status, :map
    end
  end
end
