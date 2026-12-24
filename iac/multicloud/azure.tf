# ============================ Azure: Linux VM Standard_B1s + Storage account
resource "azurerm_resource_group" "edge" {
  count    = var.enable_azure ? 1 : 0
  name     = "${var.name}-rg"
  location = var.azure_location
  tags     = local.tags
}

resource "azurerm_virtual_network" "edge" {
  count               = var.enable_azure ? 1 : 0
  name                = "${var.name}-vnet"
  address_space       = ["10.30.0.0/16"]
  location            = azurerm_resource_group.edge[0].location
  resource_group_name = azurerm_resource_group.edge[0].name
}

resource "azurerm_subnet" "edge" {
  count                = var.enable_azure ? 1 : 0
  name                 = "edge-subnet"
  resource_group_name  = azurerm_resource_group.edge[0].name
  virtual_network_name = azurerm_virtual_network.edge[0].name
  address_prefixes     = ["10.30.1.0/24"]
}

resource "azurerm_network_security_group" "edge" {
  count               = var.enable_azure ? 1 : 0
  name                = "${var.name}-nsg"
  location            = azurerm_resource_group.edge[0].location
  resource_group_name = azurerm_resource_group.edge[0].name

  security_rule {
    name                       = "http-admin"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "80"
    source_address_prefix      = var.allowed_ip
    destination_address_prefix = "*"
  }
  security_rule {
    name                       = "ssh-admin"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "22"
    source_address_prefix      = var.allowed_ip
    destination_address_prefix = "*"
  }
}

resource "azurerm_public_ip" "edge" {
  count               = var.enable_azure ? 1 : 0
  name                = "${var.name}-pip"
  location            = azurerm_resource_group.edge[0].location
  resource_group_name = azurerm_resource_group.edge[0].name
  allocation_method   = "Static"
  sku                 = "Standard"
}

resource "azurerm_network_interface" "edge" {
  count               = var.enable_azure ? 1 : 0
  name                = "${var.name}-nic"
  location            = azurerm_resource_group.edge[0].location
  resource_group_name = azurerm_resource_group.edge[0].name
  ip_configuration {
    name                          = "ipconfig"
    subnet_id                     = azurerm_subnet.edge[0].id
    private_ip_address_allocation = "Dynamic"
    public_ip_address_id          = azurerm_public_ip.edge[0].id
  }
}

resource "azurerm_network_interface_security_group_association" "edge" {
  count                     = var.enable_azure ? 1 : 0
  network_interface_id      = azurerm_network_interface.edge[0].id
  network_security_group_id = azurerm_network_security_group.edge[0].id
}

resource "azurerm_storage_account" "evidence" {
  count                           = var.enable_azure ? 1 : 0
  name                            = substr(replace("${var.name}az${random_id.suffix.hex}", "-", ""), 0, 24)
  resource_group_name             = azurerm_resource_group.edge[0].name
  location                        = azurerm_resource_group.edge[0].location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false
  tags                            = local.tags
}

resource "azurerm_storage_container" "evidence" {
  count                 = var.enable_azure ? 1 : 0
  name                  = "evidence"
  storage_account_id    = azurerm_storage_account.evidence[0].id
  container_access_type = "private"
}

resource "azurerm_linux_virtual_machine" "edge" {
  count                 = var.enable_azure ? 1 : 0
  name                  = "${var.name}-azure"
  resource_group_name   = azurerm_resource_group.edge[0].name
  location              = azurerm_resource_group.edge[0].location
  size                  = var.azure_vm_size
  admin_username        = "azureuser"
  network_interface_ids = [azurerm_network_interface.edge[0].id]
  custom_data = base64encode(templatefile("${path.module}/edge-node.sh.tftpl", {
    cloud = "Microsoft Azure", region = var.azure_location, bucket = azurerm_storage_account.evidence[0].name
  }))

  admin_ssh_key {
    username   = "azureuser"
    public_key = var.ssh_public_key
  }
  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "Standard_LRS"
  }
  source_image_reference {
    publisher = "Canonical"
    offer     = "0001-com-ubuntu-server-jammy"
    sku       = "22_04-lts-gen2"
    version   = "latest"
  }
  tags = local.tags
}
