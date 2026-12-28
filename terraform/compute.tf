data "aws_ami" "latest_al2023" {
    most_recent = true
    owners = ["amazon"]

    filter {
        name   = "name"
        values = ["al2023-ami-2023.*-x86_64"]
    }
}

resource "aws_instance" "subnet_router" {
  count                  = 2
  ami                    = data.aws_ami.latest_al2023.id
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.public[count.index].id
  source_dest_check      = false
  iam_instance_profile   = aws_iam_instance_profile.router.name # SSM 접속 권한
  vpc_security_group_ids = [aws_security_group.router.id]       # 중계 서버 보안 그룹

  metadata_options {
    http_tokens = "required"
  }

  lifecycle {
    ignore_changes = [ami]
  }

  user_data = <<-EOF
    #!/bin/bash
    # 1. 남의 데이터를 전달할 수 있게 IP 포워딩 켜기
    echo 'net.ipv4.ip_forward = 1' > /etc/sysctl.d/99-tailscale.conf
    sysctl -p /etc/sysctl.d/99-tailscale.conf

    # 2. VPC 안으로 가는 통신은 항상 VPC 길로 (부팅할 때마다 적용)
    cat > /etc/systemd/system/vpc-route.service <<'UNIT'
    [Unit]
    Description=Keep VPC traffic on the VPC route
    After=network-online.target
    Wants=network-online.target
    [Service]
    Type=oneshot
    RemainAfterExit=yes
    ExecStart=/usr/sbin/ip rule add to 10.0.0.0/16 priority 2500 lookup main
    [Install]
    WantedBy=multi-user.target
    UNIT
    systemctl daemon-reload
    systemctl enable --now vpc-route.service

    # 3. Tailscale 설치
    until curl -fsSL https://tailscale.com/install.sh -o /tmp/tailscale-install.sh; do sleep 5; done
    sh /tmp/tailscale-install.sh

    # 4. 큰 데이터(DB 덤프, 복제)가 터널에서 멈추지 않게 패킷 크기 맞추기 (부팅할 때마다 적용)
    dnf install -y iptables-nft
    cat > /etc/systemd/system/mss-clamp.service <<'UNIT'
    [Unit]
    Description=Clamp TCP MSS for the Tailscale tunnel
    After=network-online.target
    Wants=network-online.target
    [Service]
    Type=oneshot
    RemainAfterExit=yes
    ExecStart=/usr/sbin/iptables -t mangle -A FORWARD -o tailscale0 -p tcp -m tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu
    [Install]
    WantedBy=multi-user.target
    UNIT
    systemctl daemon-reload
    systemctl enable --now mss-clamp.service

    # 5. 로그인하면서 AWS 대역을 알리고, 사내 대역을 받기
    tailscale up --auth-key='${var.tailscale_auth_key}' --hostname=aws-router-${count.index + 1} --advertise-routes=10.0.0.0/16 --accept-routes --snat-subnet-routes=false
  EOF
}
