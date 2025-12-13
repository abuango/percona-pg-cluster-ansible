# Local Customizations

This directory is for **local overrides** that should NOT be committed to git.

All files in this directory (except this README and .example files) are ignored by git.

## Available Customization Files

### `inventory.yml`
Override or extend the main inventory with your actual server IPs.

```bash
cp inventory.yml.example inventory.yml
# Edit with your actual IPs
```

### `vars.yml`
Override any variables from `group_vars/all/main.yml`.

```bash
cp vars.yml.example vars.yml
# Edit with your custom values
```

### `.env`
Your actual credentials file (copy from root `.env.example`).

```bash
cp ../.env.example .env
# Fill in your credentials
```

## Usage

### Using Local Inventory

```bash
# Source your local credentials
set -a; source local/.env; set +a

# Deploy using local inventory
ansible-playbook -i local/inventory.yml playbooks/site.yml
```

### Using Local Variables

```bash
ansible-playbook -i local/inventory.yml playbooks/site.yml -e @local/vars.yml
```

### Combining Both

```bash
set -a; source local/.env; set +a
ansible-playbook -i local/inventory.yml playbooks/site.yml -e @local/vars.yml
```

## File Organization

```
local/
├── README.md           # This file (tracked)
├── inventory.yml.example  # Template (tracked)
├── vars.yml.example    # Template (tracked)
├── inventory.yml       # Your actual inventory (ignored)
├── vars.yml           # Your variable overrides (ignored)
└── .env               # Your credentials (ignored)
```
