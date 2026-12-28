data "aws_availability_zones" "available" {
    state = "available"

    filter {
        name   = "opt-in-status"
        values = ["opt-in-not-required"]
    }
}

resource "aws_vpc" "main" {
    cidr_block = "10.0.0.0/16"
}

resource "aws_subnet" "public" {
    count = 2
    vpc_id            = aws_vpc.main.id
    cidr_block        = cidrsubnet(aws_vpc.main.cidr_block, 8, count.index + 1)
    availability_zone = data.aws_availability_zones.available.names[count.index]
    map_public_ip_on_launch = true

    lifecycle {
        ignore_changes = [availability_zone]
    }
}

resource "aws_internet_gateway" "main" {
    vpc_id = aws_vpc.main.id
}

resource "aws_route_table" "public_rt" {
    vpc_id = aws_vpc.main.id

    route {
        cidr_block = "0.0.0.0/0"
        gateway_id = aws_internet_gateway.main.id
    }
}

resource "aws_route_table_association" "public" {
    count          = 2
    subnet_id      = aws_subnet.public[count.index].id
    route_table_id = aws_route_table.public_rt.id
}

resource "aws_subnet" "private" {
    count = 4
    vpc_id            = aws_vpc.main.id
    cidr_block        = cidrsubnet(aws_vpc.main.cidr_block, 8, count.index + 3)
    availability_zone = data.aws_availability_zones.available.names[count.index % 2]

    lifecycle {
        ignore_changes = [availability_zone]
    }
}

resource "aws_route_table" "private_rt" {
    vpc_id = aws_vpc.main.id
}

resource "aws_route" "to_onprem" {
    route_table_id = aws_route_table.private_rt.id
    destination_cidr_block = "172.16.10.0/24"
    network_interface_id = aws_instance.subnet_router[0].primary_network_interface_id

    lifecycle {
      ignore_changes = [ network_interface_id ]
    }
}

resource "aws_route_table_association" "private" {
    count = 4
    subnet_id = aws_subnet.private[count.index].id
    route_table_id = aws_route_table.private_rt.id
}