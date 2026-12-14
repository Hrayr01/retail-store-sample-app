variable "region" {
  type    = string
  default = "eu-central-1"
}

variable "project" {
  type    = string
  default = "retail"
}

variable "image_tag" {
  description = "Tag of the images to deploy (the pipeline passes the git commit SHA)"
  type        = string
}

variable "vpc_cidr" {
  type    = string
  default = "10.0.0.0/16"
}
