# Variables no sensibles de producción (versionadas). Los object IDs son la salida de infra/bootstrap/bootstrap.sh:
# no son secretos, pero sin valores reales la validación de variables.tf rechaza el plan.
location            = "brazilsouth"
resource_group_name = "rg-mbco-reto"
cluster_name        = "aks-mbco-reto"
app_namespace       = "mbco-reto-ns"

release_principal_object_id = "REEMPLAZAR-con-RELEASE_PRINCIPAL_OBJECT_ID"
deploy_principal_object_id  = "REEMPLAZAR-con-DEPLOY_PRINCIPAL_OBJECT_ID"

# Opcional: object IDs de usuarios/grupos administradores del clúster.
cluster_admin_object_ids = []
