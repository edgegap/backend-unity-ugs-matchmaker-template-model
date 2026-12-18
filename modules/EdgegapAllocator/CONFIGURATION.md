# Edgegap allocator configuration

Get started with [Edgegap's Documentation](https://docs.edgegap.com).

[Read more about switching from Multiplay.](https://docs.edgegap.com/docs/tools-and-integrations/switch-from-multiplay#start-deployments-from-ugs-matchmaker).

## Required secrets

Add these secrets in the [Unity Dashboard](https://cloud.unity.com) under **Administration** > **Secrets**:

- `EDGEGAP_API_TOKEN` - Your Edgegap API token, stored with the `token ` prefix (`token <your token>`). The module sends the secret value unchanged as the `Authorization` header, so a bare token is rejected with 401.

Create your token in the [Edgegap Console](https://app.edgegap.com/user-settings?tab=tokens) (User Settings > Tokens).

## Set up with the API

`scripts/edgegap-setup.sh` (or `scripts/edgegap-setup.ps1` on Windows) creates everything on the Edgegap side from your token: the container registry, the application, and an application version that exposes the port the allocator waits for. It pushes your Linux server image with short-lived registry credentials and deletes those credentials when it is done. Re-running it reuses the registry and the application and updates the version.

```sh
export EDGEGAP_API_TOKEN="token <your API token>"
docker build --platform linux/amd64 -t my-server:local .      # your dedicated server image
scripts/edgegap-setup.sh --image my-server:local --app my-app --port 7777 --protocol UDP --port-name gameport
```

```powershell
$env:EDGEGAP_API_TOKEN = "token <your API token>"
.\scripts\edgegap-setup.ps1 -Image my-server:local -App my-app -Port 7777 -Protocol UDP -PortName gameport
```

The script prints the three values for the constants below (`ApplicationName`, `VersionName`, `PortName`). The version name defaults to the UTC time (`YYYYMMDD-HHMM`); pass `--version` / `-Version` to choose another.

The same steps with `curl`:

```sh
API=https://api.edgegap.com; AUTH="Authorization: $EDGEGAP_API_TOKEN"
# 1. registry (idempotent) and short-lived credentials (the field `secret` is the password)
curl -X POST "$API/v3/container-registry" -H "$AUTH"
curl -X POST "$API/v3/container-registry/short-lived-credentials" -H "$AUTH" -H 'Content-Type: application/json' -d '{"label":"setup"}'
# 2. docker login registry.edgegap.com --username <username> --password-stdin, then docker push
curl -X DELETE "$API/v3/container-registry/short-lived-credentials/<id>" -H "$AUTH"
# 3. application and version
curl -X POST "$API/v1/app" -H "$AUTH" -H 'Content-Type: application/json' -d '{"name":"my-app","is_active":true,"image":"<base64 icon>"}'
curl -X POST "$API/v1/app/my-app/version" -H "$AUTH" -H 'Content-Type: application/json' -d '{"name":"20261217-1200","is_active":true,"docker_repository":"registry.edgegap.com","registry_profile":"Edgegap","docker_image":"<project>/my-app","docker_tag":"20261217-1200","req_cpu":256,"req_memory":512,"req_video":0,"max_duration":30,"ports":[{"port":7777,"protocol":"UDP","to_check":true,"tls_upgrade":false,"name":"gameport"}]}'
```

You can also create the application and version in the [Edgegap Console](https://app.edgegap.com/application-management/applications/list).

## Required code changes

Edit `Project/EdgegapAllocator.cs` and update these constants:

### ApplicationName (line 38)

```csharp
private const string ApplicationName = "MyApp"; // TODO: Replace with actual application name
```

Replace with your Edgegap application name (the `--app` value of the setup script, also listed in the
[Applications List](https://app.edgegap.com/application-management/applications/list)).

### VersionName (line 39)

```csharp
private const string VersionName = "MyVersion"; // TODO: Replace with actual version name
```

Replace with your Edgegap application's version name you want to use.

### PortName (line 40)

```csharp
private const string PortName = "gameport"; // TODO: Replace with actual port name
```

Replace with your Edgegap application version's port name that will be used for players to connect.
