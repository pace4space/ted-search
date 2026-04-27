locals {
  # Construct Git URL with embedded credentials from deploy token
  git_repo_base = var.git_repo_url != "" ? var.git_repo_url : "https://gitlab.com/junkins1/ted-search.git"
  
  git_repo_url_with_creds = var.git_deploy_token != "" && var.git_deploy_value != "" ? (
    replace(
      local.git_repo_base,
      "https://",
      "https://${var.git_deploy_token}:${var.git_deploy_value}@"
    )
  ) : local.git_repo_base
}
